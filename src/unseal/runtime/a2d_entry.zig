const std = @import("std");
const std_compat = @import("compat");
const protocol = @import("a2d_protocol.zig");
const execution_request_mod = @import("execution_request.zig");
const lease_mod = @import("lease.zig");
const lease_store_mod = @import("lease_store.zig");
const runtime_spec_mod = @import("runtime_spec.zig");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn normalizeStsJson(allocator: std.mem.Allocator, sts: ?protocol.StsPayload) !?[]u8 {
    if (sts) |value| return try std.json.Stringify.valueAlloc(allocator, value, .{});
    return null;
}

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |slice| slice,
        else => null,
    };
}

fn roomIdFromD2DPayload(allocator: std.mem.Allocator, payload: ?protocol.D2DPayload) !?[]u8 {
    if (payload) |value| return try allocator.dupe(u8, value.room_id);
    return null;
}

fn roomIdFromTaskExecuteContent(
    allocator: std.mem.Allocator,
    content: protocol.TaskExecuteContent,
) !?[]u8 {
    if (content.room_context) |value| return try allocator.dupe(u8, value.room_id);
    return try roomIdFromD2DPayload(allocator, content.d2d_payload);
}

fn validateContextAssignContent(content: protocol.ContextAssignContent) !void {
    if (content.agent_id.len == 0) return error.InvalidContextAssignAgentId;
    if (content.provider.len == 0) return error.InvalidContextAssignProvider;
    if (content.model.len == 0) return error.InvalidContextAssignModel;

    const api_key = content.api_key orelse return error.InvalidContextAssignApiKey;
    if (api_key.len == 0) return error.InvalidContextAssignApiKey;

    if (content.expires_at_ms <= 0) return error.InvalidContextAssignExpiresAt;

    if (content.sts) |sts| {
        if (sts.credentials.access_key_id.len == 0 or
            sts.credentials.secret_access_key.len == 0 or
            sts.credentials.session_token.len == 0 or
            sts.credentials.expiration.len == 0)
        {
            return error.InvalidContextAssignStsCredentials;
        }

        if (sts.s3_config.endpoint.len == 0 or
            sts.s3_config.region.len == 0 or
            sts.s3_config.bucket.len == 0 or
            sts.s3_config.prefix.len == 0)
        {
            return error.InvalidContextAssignStsS3Config;
        }
    }
}

fn transportContextFromD2DPayload(allocator: std.mem.Allocator, payload: ?protocol.D2DPayload) !?A2DTransportContext {
    if (payload) |value| {
        var context = A2DTransportContext{
            .event_type = try allocator.dupe(u8, value.event_type),
            .content_json = undefined,
        };
        errdefer allocator.free(context.event_type);
        context.content_json = try allocator.dupe(u8, value.content_json);
        return context;
    }
    return null;
}

fn deriveThreadIdFromD2DPayload(allocator: std.mem.Allocator, payload: ?protocol.D2DPayload) !?[]u8 {
    const value = payload orelse return null;
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, value.content_json, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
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

fn deriveThreadIdFromTaskExecuteContent(
    allocator: std.mem.Allocator,
    content: protocol.TaskExecuteContent,
) !?[]u8 {
    if (content.room_context) |value| {
        if (value.thread_id) |thread_id| return try allocator.dupe(u8, thread_id);
        return null;
    }
    return try deriveThreadIdFromD2DPayload(allocator, content.d2d_payload);
}

fn emptyExecutionRequest(mode: execution_request_mod.ExecutionMode) execution_request_mod.ExecutionRequest {
    return .{
        .sender_user_id = &.{},
        .sender_device_id = &.{},
        .agent_id = &.{},
        .mode = mode,
        .room_id = null,
        .thread_id = null,
        .payload = switch (mode) {
            .conversational_turn => .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = &.{},
                },
            },
            .tool_call => .{
                .tool_call = .{
                    .call_id = null,
                    .tool_name = &.{},
                    .arguments_json = &.{},
                },
            },
        },
    };
}

fn executionRequestFromTaskExecute(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    agent_id: []const u8,
    content: protocol.TaskExecuteContent,
) !execution_request_mod.ExecutionRequest {
    const task_id = try dupeOptional(allocator, content.task_id);
    errdefer if (task_id) |value| allocator.free(value);
    const prompt = try allocator.dupe(u8, content.prompt);
    errdefer allocator.free(prompt);

    var request = emptyExecutionRequest(.conversational_turn);
    errdefer request.deinit(allocator);

    request.sender_user_id = try allocator.dupe(u8, sender.sender_user_id);
    request.sender_device_id = try allocator.dupe(u8, sender.sender_device_id);
    request.agent_id = try allocator.dupe(u8, agent_id);
    request.room_id = try roomIdFromTaskExecuteContent(allocator, content);
    request.thread_id = try deriveThreadIdFromTaskExecuteContent(allocator, content);
    request.payload = .{
        .conversational_turn = .{
            .task_id = task_id,
            .prompt = prompt,
        },
    };
    try request.validate();
    return request;
}

fn executionRequestFromToolExecute(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    agent_id: []const u8,
    content: protocol.ToolExecuteContent,
) !execution_request_mod.ExecutionRequest {
    const call_id = try allocator.dupe(u8, content.call_id);
    errdefer allocator.free(call_id);
    const tool_name = try allocator.dupe(u8, content.tool_name);
    errdefer allocator.free(tool_name);
    const arguments_json = try allocator.dupe(u8, content.arguments_json);
    errdefer allocator.free(arguments_json);

    var request = emptyExecutionRequest(.tool_call);
    errdefer request.deinit(allocator);

    request.sender_user_id = try allocator.dupe(u8, sender.sender_user_id);
    request.sender_device_id = try allocator.dupe(u8, sender.sender_device_id);
    request.agent_id = try allocator.dupe(u8, agent_id);
    request.room_id = try roomIdFromD2DPayload(allocator, content.d2d_payload);
    request.thread_id = try deriveThreadIdFromD2DPayload(allocator, content.d2d_payload);
    request.payload = .{
        .tool_call = .{
            .call_id = call_id,
            .tool_name = tool_name,
            .arguments_json = arguments_json,
        },
    };
    try request.validate();
    return request;
}

fn runtimeLeaseFromContextAssign(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    lease_id: ?[]const u8,
    content: protocol.ContextAssignContent,
    now_ms: i64,
) !lease_mod.RuntimeLease {
    var lease = lease_mod.RuntimeLease{
        .sender_user_id = &.{},
        .sender_device_id = &.{},
        .agent_id = &.{},
        .lease_id = &.{},
        .provider = &.{},
        .model = &.{},
        .api_key = &.{},
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = now_ms,
        .expires_at_ms = content.expires_at_ms,
        .content_hash = &.{},
    };
    errdefer lease.deinit(allocator);

    lease.sender_user_id = try allocator.dupe(u8, sender.sender_user_id);
    lease.sender_device_id = try allocator.dupe(u8, sender.sender_device_id);
    lease.agent_id = try allocator.dupe(u8, content.agent_id);
    lease.lease_id = try allocator.dupe(u8, lease_id orelse "");
    lease.provider = try allocator.dupe(u8, content.provider);
    lease.model = try allocator.dupe(u8, content.model);
    lease.api_key = try allocator.dupe(u8, content.api_key.?);
    lease.base_url = try dupeOptional(allocator, content.base_url);
    lease.soul = try dupeOptional(allocator, content.soul);
    lease.sts = try normalizeStsJson(allocator, content.sts);
    lease.content_hash = try allocator.dupe(u8, "");
    return lease;
}

fn replaceContentHash(allocator: std.mem.Allocator, lease: *lease_mod.RuntimeLease) !void {
    const new_hash = try lease_mod.RuntimeLease.computeContentHash(allocator, lease.*);
    allocator.free(lease.content_hash);
    lease.content_hash = new_hash;
}

fn leaseAssignedOutcomeFromLease(
    allocator: std.mem.Allocator,
    lease: lease_mod.RuntimeLease,
) !LeaseAssignedOutcome {
    var outcome = LeaseAssignedOutcome{
        .agent_id = try allocator.dupe(u8, lease.agent_id),
        .content_hash = undefined,
        .expires_at_ms = lease.expires_at_ms,
    };
    errdefer allocator.free(outcome.agent_id);
    outcome.content_hash = try allocator.dupe(u8, lease.content_hash);
    return outcome;
}

fn contextRequestNeededOutcome(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    requested_msgtype: protocol.A2DMsgtype,
    reason: []const u8,
) !ContextRequestNeededOutcome {
    var outcome = ContextRequestNeededOutcome{
        .requested_msgtype = requested_msgtype,
        .sender_user_id = try allocator.dupe(u8, sender.sender_user_id),
        .sender_device_id = undefined,
        .reason = undefined,
    };
    errdefer allocator.free(outcome.sender_user_id);
    outcome.sender_device_id = try allocator.dupe(u8, sender.sender_device_id);
    errdefer allocator.free(outcome.sender_device_id);
    outcome.reason = try allocator.dupe(u8, reason);
    return outcome;
}

fn contextAssignFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    const content_json =
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}
    ;
    var content = try protocol.parseContextAssignContent(testing.allocator, content_json);
    defer content.deinit(testing.allocator);

    var lease = try runtimeLeaseFromContextAssign(
        allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        "lease-a",
        content,
        1_700_000_000_000,
    );
    defer lease.deinit(allocator);
}

fn taskRequestFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    const content_json =
        \\{"taskId":"task-1","prompt":"Reply in room","d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":{"body":"hi","m.relates_to":{"event_id":"$thread"}}}}
    ;
    var content = try protocol.parseTaskExecuteContent(testing.allocator, content_json);
    defer content.deinit(testing.allocator);

    var request = try executionRequestFromTaskExecute(
        allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        "agent-a",
        content,
    );
    defer request.deinit(allocator);
}

fn handleContextAssignFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-live","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}}
    ;

    var outcome = try entry.handle(
        allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_000,
    );
    defer outcome.deinit(allocator);
}

pub const SenderIdentity = struct {
    sender_user_id: []const u8,
    sender_device_id: []const u8,
};

pub const LeaseAssignedOutcome = struct {
    agent_id: []u8,
    content_hash: []u8,
    expires_at_ms: i64,

    pub fn deinit(self: *LeaseAssignedOutcome, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_id);
        allocator.free(self.content_hash);
    }
};

pub const A2DTransportContext = struct {
    event_type: []u8,
    content_json: []u8,

    pub fn deinit(self: *A2DTransportContext, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

pub const ExecutionOutcome = struct {
    runtime_spec: runtime_spec_mod.RuntimeSpec,
    execution_request: execution_request_mod.ExecutionRequest,
    transport_context: ?A2DTransportContext,

    pub fn deinit(self: *ExecutionOutcome, allocator: std.mem.Allocator) void {
        self.runtime_spec.deinit(allocator);
        self.execution_request.deinit(allocator);
        if (self.transport_context) |*value| value.deinit(allocator);
    }
};

pub const ContextRequestNeededOutcome = struct {
    requested_msgtype: protocol.A2DMsgtype,
    sender_user_id: []u8,
    sender_device_id: []u8,
    reason: []u8,

    pub fn deinit(self: *ContextRequestNeededOutcome, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
        allocator.free(self.reason);
    }
};

pub const EntryOutcome = union(enum) {
    lease_assigned: LeaseAssignedOutcome,
    execution_ready: ExecutionOutcome,
    context_request_needed: ContextRequestNeededOutcome,

    pub fn deinit(self: *EntryOutcome, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .lease_assigned => |*value| value.deinit(allocator),
            .execution_ready => |*value| value.deinit(allocator),
            .context_request_needed => |*value| value.deinit(allocator),
        }
    }
};

pub const A2DEntry = struct {
    lease_store: *lease_store_mod.LeaseStore,

    pub fn init(lease_store: *lease_store_mod.LeaseStore) A2DEntry {
        return .{ .lease_store = lease_store };
    }

    pub fn handle(
        self: *A2DEntry,
        allocator: std.mem.Allocator,
        sender: SenderIdentity,
        content_json: []const u8,
        now_ms: i64,
    ) !EntryOutcome {
        var envelope = try protocol.parseEnvelope(allocator, content_json);
        defer envelope.deinit(allocator);

        switch (envelope.msgtype) {
            .context_assign => {
                var content = try protocol.parseContextAssignContent(allocator, envelope.inner_content_json);
                defer content.deinit(allocator);
                try validateContextAssignContent(content);

                var lease = try runtimeLeaseFromContextAssign(allocator, sender, envelope.lease_id, content, now_ms);
                defer lease.deinit(allocator);
                try replaceContentHash(allocator, &lease);

                const save_decision = try self.lease_store.save(lease);
                const lease_assigned = switch (save_decision) {
                    .saved => try leaseAssignedOutcomeFromLease(allocator, lease),
                    .kept_existing => blk: {
                        var current = (try self.lease_store.loadActiveForSender(
                            allocator,
                            sender.sender_user_id,
                            sender.sender_device_id,
                            now_ms,
                        )) orelse return error.MissingActiveLeaseAfterSave;
                        defer current.deinit(allocator);
                        break :blk try leaseAssignedOutcomeFromLease(allocator, current);
                    },
                };
                return .{
                    .lease_assigned = lease_assigned,
                };
            },
            .task_execute => {
                var lease = (try self.lease_store.loadActiveForSender(
                    allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return .{
                    .context_request_needed = try contextRequestNeededOutcome(
                        allocator,
                        sender,
                        .task_execute,
                        "request context.assign before task.execute",
                    ),
                };
                defer lease.deinit(allocator);

                var content = try protocol.parseTaskExecuteContent(allocator, envelope.inner_content_json);
                defer content.deinit(allocator);

                var runtime_spec = try runtime_spec_mod.RuntimeSpec.fromLease(allocator, lease);
                errdefer runtime_spec.deinit(allocator);
                var transport_context = try transportContextFromD2DPayload(allocator, content.d2d_payload);
                errdefer if (transport_context) |*value| value.deinit(allocator);
                var request = try executionRequestFromTaskExecute(
                    allocator,
                    sender,
                    lease.agent_id,
                    content,
                );
                errdefer request.deinit(allocator);

                return .{
                    .execution_ready = .{
                        .runtime_spec = runtime_spec,
                        .execution_request = request,
                        .transport_context = transport_context,
                    },
                };
            },
            .tool_execute => {
                var lease = (try self.lease_store.loadActiveForSender(
                    allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return .{
                    .context_request_needed = try contextRequestNeededOutcome(
                        allocator,
                        sender,
                        .tool_execute,
                        "request context.assign before tool.execute",
                    ),
                };
                defer lease.deinit(allocator);

                var content = try protocol.parseToolExecuteContent(allocator, envelope.inner_content_json);
                defer content.deinit(allocator);

                var runtime_spec = try runtime_spec_mod.RuntimeSpec.fromLease(allocator, lease);
                errdefer runtime_spec.deinit(allocator);
                var transport_context = try transportContextFromD2DPayload(allocator, content.d2d_payload);
                errdefer if (transport_context) |*value| value.deinit(allocator);
                var request = try executionRequestFromToolExecute(
                    allocator,
                    sender,
                    lease.agent_id,
                    content,
                );
                errdefer request.deinit(allocator);

                return .{
                    .execution_ready = .{
                        .runtime_spec = runtime_spec,
                        .execution_request = request,
                        .transport_context = transport_context,
                    },
                };
            },
            else => return error.UnsupportedA2DMsgtype,
        }
    }
};

fn expectRejectedContextAssign(content_json: []const u8, expected_error: anytype) !void {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    try testing.expectError(expected_error, entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_000,
    ));

    var active = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_000_000,
    );
    defer if (active) |*value| value.deinit(testing.allocator);
    try testing.expect(active == null);
}

test "context.assign through A2DEntry persists a lease and yields lease outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-live","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_000,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .lease_assigned => |value| {
            try testing.expectEqualStrings("agent-a", value.agent_id);
        },
        else => return error.UnexpectedOutcome,
    }

    var loaded = try store.load(
        testing.allocator,
        .{
            .sender_user_id = "@alice:example.com",
            .sender_device_id = "device-a",
            .agent_id = "agent-a",
        },
        1_700_000_000_000,
    );
    defer if (loaded) |*value| value.deinit(testing.allocator);

    try testing.expect(loaded != null);
    try testing.expectEqualStrings("Be helpful.", loaded.?.soul.?);
}

test "context.assign replay with older expiry does not evict fresher active lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const current_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-new","apiKey":"sk-live","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"current","expires_at":"2026-04-07T12:30:00Z"}}
    ;
    const replay_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-old","apiKey":"sk-live","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"stale","expires_at":"2026-04-07T12:00:00Z"}}
    ;

    var first = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        current_json,
        1_700_000_000_000,
    );
    defer first.deinit(testing.allocator);
    var replay = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        replay_json,
        1_700_000_000_500,
    );
    defer replay.deinit(testing.allocator);

    switch (replay) {
        .lease_assigned => |value| {
            try testing.expectEqualStrings("agent-new", value.agent_id);
        },
        else => return error.UnexpectedOutcome,
    }

    var active = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_000_500,
    );
    defer if (active) |*value| value.deinit(testing.allocator);
    try testing.expect(active != null);
    try testing.expectEqualStrings("agent-new", active.?.agent_id);
    try testing.expectEqualStrings("current", active.?.soul.?);
}

test "context.assign same expiry different content replaces active lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const first_json =
        \\{"content":{"agent":{"id":"agent-a","apiKey":"sk-old","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"current","expires_at":"2026-04-07T12:30:00Z"},"msgtype":"context.assign"}
    ;
    const update_json =
        \\{"content":{"agent":{"id":"agent-a","apiKey":"sk-new","baseUrl":"https://api.anthropic.example.com","provider":"anthropic","model":"claude-opus-4-5"},"soul":"updated","expires_at":"2026-04-07T12:30:00Z"},"msgtype":"context.assign"}
    ;

    var first = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        first_json,
        1_700_000_000_000,
    );
    defer first.deinit(testing.allocator);
    var updated = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        update_json,
        1_700_000_000_500,
    );
    defer updated.deinit(testing.allocator);

    switch (updated) {
        .lease_assigned => |value| try testing.expectEqualStrings("agent-a", value.agent_id),
        else => return error.UnexpectedOutcome,
    }

    var active = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_000_500,
    );
    defer if (active) |*value| value.deinit(testing.allocator);
    try testing.expect(active != null);
    try testing.expectEqualStrings("anthropic", active.?.provider);
    try testing.expectEqualStrings("claude-opus-4-5", active.?.model);
    try testing.expectEqualStrings("sk-new", active.?.api_key);
    try testing.expectEqualStrings("updated", active.?.soul.?);
    try testing.expectEqualStrings("https://api.anthropic.example.com", active.?.base_url.?);
}

test "A2DEntry rejects valid-json non-object envelopes" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    try testing.expectError(error.InvalidA2DEnvelope, entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        \\[]
    ,
        1_700_000_000_000,
    ));
}

test "context.assign rejects empty agent id at ingress" {
    try expectRejectedContextAssign(
        \\{"msgtype":"context.assign","content":{"agent":{"id":"","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-07T12:30:00Z"}}
    ,
        error.InvalidContextAssignAgentId,
    );
}

test "context.assign rejects empty api key at ingress" {
    try expectRejectedContextAssign(
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-07T12:30:00Z"}}
    ,
        error.InvalidContextAssignApiKey,
    );
}

test "context.assign rejects non-positive expiry at ingress" {
    try expectRejectedContextAssign(
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":0}}
    ,
        error.InvalidContextAssignExpiresAt,
    );
}

test "context.assign rejects incomplete sts credentials at ingress" {
    try expectRejectedContextAssign(
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}}
    ,
        error.InvalidContextAssignStsCredentials,
    );
}

test "context.assign rejects incomplete sts s3 config at ingress" {
    try expectRejectedContextAssign(
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}}
    ,
        error.InvalidContextAssignStsS3Config,
    );
}

test "task.execute with active lease yields execution request with resolved agent and prompt" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"bucket\":\"one\"}"),
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Summarize the repo"}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("agent-a", value.execution_request.agent_id);
            switch (value.execution_request.payload) {
                .conversational_turn => |turn| try testing.expectEqualStrings("Summarize the repo", turn.prompt),
                else => return error.UnexpectedOutcome,
            }
        },
        else => return error.UnexpectedOutcome,
    }
}

test "A2DEntry routes by top-level msgtype even when nested content includes msgtype" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"content":{"msgtype":"tool.execute","taskId":"task-1","prompt":"still a task"},"msgtype":"task.execute"}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| switch (value.execution_request.payload) {
            .conversational_turn => |turn| try testing.expectEqualStrings("still a task", turn.prompt),
            else => return error.UnexpectedOutcome,
        },
        else => return error.UnexpectedOutcome,
    }
}

test "tool.execute with active lease yields normalized tool request" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"shell","arguments":{"command":"pwd"}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| switch (value.execution_request.payload) {
            .tool_call => |call| {
                try testing.expectEqualStrings("shell", call.tool_name);
                try testing.expect(std.mem.indexOf(u8, call.arguments_json, "pwd") != null);
            },
            else => return error.UnexpectedOutcome,
        },
        else => return error.UnexpectedOutcome,
    }
}

test "task.execute derives thread binding from d2d payload in A2D entry" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Reply in room","d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":{"body":"hi","m.relates_to":{"event_id":"$thread"}}}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("!room:test", value.execution_request.room_id.?);
            try testing.expectEqualStrings("$thread", value.execution_request.thread_id.?);
            try testing.expect(value.transport_context != null);
            try testing.expectEqualStrings("m.room.message", value.transport_context.?.event_type);
            try testing.expect(std.mem.indexOf(u8, value.transport_context.?.content_json, "\"body\":\"hi\"") != null);
        },
        else => return error.UnexpectedOutcome,
    }
}

test "task.execute prefers canonical room_context over d2d payload compatibility shim" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"task_id":"task-1","prompt":"Reply in room","delegation":{"mode":"allow_local_subagents","max_subagents":2},"room_context":{"room_id":"!canonical:test","thread_id":"$canonical"},"d2d_payload":{"room_id":"!compat:test","event_type":"m.room.message","content":{"body":"hi","m.relates_to":{"event_id":"$compat"}}}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("!canonical:test", value.execution_request.room_id.?);
            try testing.expectEqualStrings("$canonical", value.execution_request.thread_id.?);
            try testing.expect(value.transport_context != null);
            try testing.expectEqualStrings("m.room.message", value.transport_context.?.event_type);
            try testing.expect(std.mem.indexOf(u8, value.transport_context.?.content_json, "\"body\":\"hi\"") != null);
        },
        else => return error.UnexpectedOutcome,
    }
}

test "task.execute tolerates malformed d2d payload content when deriving thread binding" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Reply in room","d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":"not-json"}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("!room:test", value.execution_request.room_id.?);
            try testing.expect(value.execution_request.thread_id == null);
            switch (value.execution_request.payload) {
                .conversational_turn => |turn| try testing.expectEqualStrings("Reply in room", turn.prompt),
                else => return error.UnexpectedOutcome,
            }
        },
        else => return error.UnexpectedOutcome,
    }
}

test "tool.execute tolerates malformed d2d payload content when deriving thread binding" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try store.save(lease);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"shell","arguments":{"command":"pwd"},"d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":"not-json"}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("!room:test", value.execution_request.room_id.?);
            try testing.expect(value.execution_request.thread_id == null);
            switch (value.execution_request.payload) {
                .tool_call => |call| try testing.expectEqualStrings("shell", call.tool_name),
                else => return error.UnexpectedOutcome,
            }
        },
        else => return error.UnexpectedOutcome,
    }
}

test "A2DEntry context.assign releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, contextAssignFailureImpl, .{});
}

test "A2DEntry task request builder releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, taskRequestFailureImpl, .{});
}

test "A2DEntry context.assign handles content hash allocation failure safely" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, handleContextAssignFailureImpl, .{});
}

test "task.execute without valid lease yields context-request-needed outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Summarize the repo"}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .context_request_needed => |value| {
            try testing.expectEqual(protocol.A2DMsgtype.task_execute, value.requested_msgtype);
            try testing.expectEqualStrings("@alice:example.com", value.sender_user_id);
            try testing.expectEqualStrings("device-a", value.sender_device_id);
        },
        else => return error.UnexpectedOutcome,
    }
}

test "tool.execute without valid lease yields context-request-needed outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"shell","arguments":{"command":"pwd"}}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .context_request_needed => |value| {
            try testing.expectEqual(protocol.A2DMsgtype.tool_execute, value.requested_msgtype);
            try testing.expectEqualStrings("@alice:example.com", value.sender_user_id);
            try testing.expectEqualStrings("device-a", value.sender_device_id);
        },
        else => return error.UnexpectedOutcome,
    }
}

test "sender-pair resolution chooses freshest matching lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var older = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-old"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "old"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer older.deinit(testing.allocator);
    var newer = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-new"),
        .provider = try testing.allocator.dupe(u8, "anthropic"),
        .model = try testing.allocator.dupe(u8, "claude-opus-4-5"),
        .api_key = try testing.allocator.dupe(u8, "test-key-2"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "new"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = 1_700_000_160_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer newer.deinit(testing.allocator);
    _ = try store.save(older);
    _ = try store.save(newer);

    var entry = A2DEntry.init(&store);
    const content_json =
        \\{"msgtype":"task.execute","content":{"prompt":"Which lease wins?"}}
    ;
    var outcome = try entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        content_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    switch (outcome) {
        .execution_ready => |value| {
            try testing.expectEqualStrings("agent-new", value.execution_request.agent_id);
            try testing.expectEqualStrings("anthropic", value.runtime_spec.provider);
        },
        else => return error.UnexpectedOutcome,
    }
}
