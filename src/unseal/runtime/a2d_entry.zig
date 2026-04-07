const std = @import("std");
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

fn transportContextFromD2DPayload(allocator: std.mem.Allocator, payload: ?protocol.D2DPayload) !?A2DTransportContext {
    if (payload) |value| {
        return .{
            .event_type = try allocator.dupe(u8, value.event_type),
            .content_json = try allocator.dupe(u8, value.content_json),
        };
    }
    return null;
}

fn deriveThreadIdFromD2DPayload(allocator: std.mem.Allocator, payload: ?protocol.D2DPayload) !?[]u8 {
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

fn executionRequestFromTaskExecute(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    agent_id: []const u8,
    content: protocol.TaskExecuteContent,
) !execution_request_mod.ExecutionRequest {
    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try allocator.dupe(u8, sender.sender_user_id),
        .sender_device_id = try allocator.dupe(u8, sender.sender_device_id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .conversational_turn,
        .room_id = try roomIdFromD2DPayload(allocator, content.d2d_payload),
        .thread_id = try deriveThreadIdFromD2DPayload(allocator, content.d2d_payload),
        .payload = .{
            .conversational_turn = .{
                .task_id = try dupeOptional(allocator, content.task_id),
                .prompt = try allocator.dupe(u8, content.prompt),
            },
        },
    };
    errdefer request.deinit(allocator);
    try request.validate();
    return request;
}

fn executionRequestFromToolExecute(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    agent_id: []const u8,
    content: protocol.ToolExecuteContent,
) !execution_request_mod.ExecutionRequest {
    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try allocator.dupe(u8, sender.sender_user_id),
        .sender_device_id = try allocator.dupe(u8, sender.sender_device_id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .tool_call,
        .room_id = try roomIdFromD2DPayload(allocator, content.d2d_payload),
        .thread_id = try deriveThreadIdFromD2DPayload(allocator, content.d2d_payload),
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

fn runtimeLeaseFromContextAssign(
    allocator: std.mem.Allocator,
    sender: SenderIdentity,
    content: protocol.ContextAssignContent,
    now_ms: i64,
) !lease_mod.RuntimeLease {
    return .{
        .sender_user_id = try allocator.dupe(u8, sender.sender_user_id),
        .sender_device_id = try allocator.dupe(u8, sender.sender_device_id),
        .agent_id = try allocator.dupe(u8, content.agent_id),
        .provider = try allocator.dupe(u8, content.provider),
        .model = try allocator.dupe(u8, content.model),
        .api_key = try allocator.dupe(u8, content.api_key orelse ""),
        .base_url = try dupeOptional(allocator, content.base_url),
        .soul = try dupeOptional(allocator, content.soul),
        .sts = try normalizeStsJson(allocator, content.sts),
        .assigned_at_ms = now_ms,
        .expires_at_ms = content.expires_at_ms,
        .content_hash = try allocator.dupe(u8, ""),
    };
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
    reason: []u8,

    pub fn deinit(self: *ContextRequestNeededOutcome, allocator: std.mem.Allocator) void {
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
        const msgtype = protocol.parseMsgtype(content_json);
        const inner_content = try protocol.extractInnerContent(allocator, content_json);
        defer allocator.free(inner_content);

        switch (msgtype) {
            .context_assign => {
                var content = try protocol.parseContextAssignContent(allocator, inner_content);
                defer content.deinit(allocator);

                var lease = try runtimeLeaseFromContextAssign(allocator, sender, content, now_ms);
                defer lease.deinit(allocator);
                allocator.free(lease.content_hash);
                lease.content_hash = try lease_mod.RuntimeLease.computeContentHash(allocator, lease);

                try self.lease_store.save(lease);
                return .{
                    .lease_assigned = .{
                        .agent_id = try allocator.dupe(u8, lease.agent_id),
                        .content_hash = try allocator.dupe(u8, lease.content_hash),
                        .expires_at_ms = lease.expires_at_ms,
                    },
                };
            },
            .task_execute => {
                var lease = (try self.lease_store.loadActiveForSender(
                    allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return .{
                    .context_request_needed = .{
                        .requested_msgtype = .task_execute,
                        .reason = try allocator.dupe(u8, "request context.assign before task.execute"),
                    },
                };
                defer lease.deinit(allocator);

                var content = try protocol.parseTaskExecuteContent(allocator, inner_content);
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
                    .context_request_needed = .{
                        .requested_msgtype = .tool_execute,
                        .reason = try allocator.dupe(u8, "request context.assign before tool.execute"),
                    },
                };
                defer lease.deinit(allocator);

                var content = try protocol.parseToolExecuteContent(allocator, inner_content);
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

test "context.assign through A2DEntry persists a lease and yields lease outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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

test "task.execute with active lease yields execution request with resolved agent and prompt" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
    try store.save(lease);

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

test "tool.execute with active lease yields normalized tool request" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
    try store.save(lease);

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

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
    try store.save(lease);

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

test "task.execute without valid lease yields context-request-needed outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
        },
        else => return error.UnexpectedOutcome,
    }
}

test "tool.execute without valid lease yields context-request-needed outcome" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
        },
        else => return error.UnexpectedOutcome,
    }
}

test "sender-pair resolution chooses newest matching lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
        .expires_at_ms = 1_700_000_100_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer newer.deinit(testing.allocator);
    try store.save(older);
    try store.save(newer);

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
