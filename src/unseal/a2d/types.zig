const std = @import("std");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
}

fn freeCapabilityDescriptors(allocator: std.mem.Allocator, capabilities: []CapabilityDescriptor) void {
    for (capabilities) |*descriptor| descriptor.deinit(allocator);
    allocator.free(capabilities);
}

fn initCommandMeta(
    allocator: std.mem.Allocator,
    message_id: []const u8,
    agent_id: []const u8,
) !CommandMeta {
    var meta = CommandMeta{
        .message_id = try allocator.dupe(u8, message_id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .lease_id = null,
        .reply_to = null,
        .causation_id = null,
        .ts = 1,
        .attempt = 1,
        .deadline_ms = null,
    };
    errdefer meta.deinit(allocator);
    return meta;
}

fn initEventMeta(
    allocator: std.mem.Allocator,
    message_id: []const u8,
    agent_id: []const u8,
) !EventMeta {
    var meta = EventMeta{
        .message_id = try allocator.dupe(u8, message_id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .lease_id = null,
        .reply_to = null,
        .causation_id = null,
        .ts = 1,
        .attempt = 1,
        .deadline_ms = null,
    };
    errdefer meta.deinit(allocator);
    return meta;
}

fn cloneD2DPayload(allocator: std.mem.Allocator, payload: D2DPayload) !D2DPayload {
    var owned = D2DPayload{
        .room_id = try allocator.dupe(u8, payload.room_id),
        .event_type = try allocator.dupe(u8, payload.event_type),
        .content_json = try allocator.dupe(u8, payload.content_json),
        .thread_id = try dupeOptional(allocator, payload.thread_id),
    };
    errdefer owned.deinit(allocator);
    return owned;
}

pub const CommandKind = enum {
    context_request,
    context_assign,
    context_invalidate,
    task_execute,
    task_cancel,
    tool_execute,
    capability_list,
    capability_describe,
};

pub const EventKind = enum {
    task_accepted,
    task_progress,
    task_result,
    tool_accepted,
    tool_progress,
    tool_output,
    tool_result,
    capability_list_result,
    capability_describe_result,
    protocol_error,
};

pub const TaskResultStatus = enum {
    completed,
    failed,
};

pub const ToolResultStatus = enum {
    completed,
    failed,
};

pub const CapabilityKind = enum {
    tool,
    skill,
    device,
};

pub const D2DPayload = struct {
    room_id: []u8,
    event_type: []u8,
    content_json: []u8,
    thread_id: ?[]u8 = null,

    pub fn deinit(self: *D2DPayload, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
        freeOptional(allocator, self.thread_id);
        self.* = undefined;
    }
};

pub const CommandMeta = struct {
    message_id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8 = null,
    reply_to: ?[]u8 = null,
    causation_id: ?[]u8 = null,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64 = null,

    pub fn deinit(self: *CommandMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.message_id);
        allocator.free(self.agent_id);
        freeOptional(allocator, self.lease_id);
        freeOptional(allocator, self.reply_to);
        freeOptional(allocator, self.causation_id);
        self.* = undefined;
    }
};

pub const EventMeta = struct {
    message_id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8 = null,
    reply_to: ?[]u8 = null,
    causation_id: ?[]u8 = null,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64 = null,

    pub fn deinit(self: *EventMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.message_id);
        allocator.free(self.agent_id);
        freeOptional(allocator, self.lease_id);
        freeOptional(allocator, self.reply_to);
        freeOptional(allocator, self.causation_id);
        self.* = undefined;
    }

    pub fn clone(self: EventMeta, allocator: std.mem.Allocator) !EventMeta {
        return .{
            .message_id = try allocator.dupe(u8, self.message_id),
            .agent_id = try allocator.dupe(u8, self.agent_id),
            .lease_id = try dupeOptional(allocator, self.lease_id),
            .reply_to = try dupeOptional(allocator, self.reply_to),
            .causation_id = try dupeOptional(allocator, self.causation_id),
            .ts = self.ts,
            .attempt = self.attempt,
            .deadline_ms = self.deadline_ms,
        };
    }
};

pub const StsCredentials = struct {
    access_key_id: []u8,
    secret_access_key: []u8,
    session_token: []u8,
    expiration: []u8,

    pub fn deinit(self: *StsCredentials, allocator: std.mem.Allocator) void {
        allocator.free(self.access_key_id);
        allocator.free(self.secret_access_key);
        allocator.free(self.session_token);
        allocator.free(self.expiration);
        self.* = undefined;
    }
};

pub const S3Config = struct {
    endpoint: []u8,
    region: []u8,
    bucket: []u8,
    prefix: []u8,

    pub fn deinit(self: *S3Config, allocator: std.mem.Allocator) void {
        allocator.free(self.endpoint);
        allocator.free(self.region);
        allocator.free(self.bucket);
        allocator.free(self.prefix);
        self.* = undefined;
    }
};

pub const StsPayload = struct {
    credentials: StsCredentials,
    s3_config: S3Config,

    pub fn deinit(self: *StsPayload, allocator: std.mem.Allocator) void {
        self.credentials.deinit(allocator);
        self.s3_config.deinit(allocator);
        self.* = undefined;
    }
};

pub const CapabilityDescriptor = struct {
    name: []u8,
    kind: CapabilityKind,
    summary: []u8,
    direct_callable: bool,
    requires_agent: bool,
    parameters_json: ?[]u8 = null,

    pub fn deinit(self: *CapabilityDescriptor, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        allocator.free(self.summary);
        freeOptional(allocator, self.parameters_json);
        self.* = undefined;
    }

    pub fn clone(self: CapabilityDescriptor, allocator: std.mem.Allocator) !CapabilityDescriptor {
        return .{
            .name = try allocator.dupe(u8, self.name),
            .kind = self.kind,
            .summary = try allocator.dupe(u8, self.summary),
            .direct_callable = self.direct_callable,
            .requires_agent = self.requires_agent,
            .parameters_json = try dupeOptional(allocator, self.parameters_json),
        };
    }
};

pub const ContextRequestCommand = struct {
    reason: ?[]u8 = null,
    known_lease_id: ?[]u8 = null,
    want_memory_sync: ?bool = null,
    want_skill_index: ?bool = null,

    pub fn deinit(self: *ContextRequestCommand, allocator: std.mem.Allocator) void {
        freeOptional(allocator, self.reason);
        freeOptional(allocator, self.known_lease_id);
        self.* = undefined;
    }
};

pub const ContextAssignCommand = struct {
    agent_id: []u8,
    api_key: ?[]u8,
    base_url: ?[]u8,
    provider: []u8,
    model: []u8,
    soul: ?[]u8,
    sts: ?StsPayload,
    expires_at_ms: i64,

    pub fn deinit(self: *ContextAssignCommand, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_id);
        freeOptional(allocator, self.api_key);
        freeOptional(allocator, self.base_url);
        allocator.free(self.provider);
        allocator.free(self.model);
        freeOptional(allocator, self.soul);
        if (self.sts) |*value| value.deinit(allocator);
        self.* = undefined;
    }
};

pub const ContextInvalidateCommand = struct {
    lease_id: ?[]u8,
    reason: ?[]u8,

    pub fn deinit(self: *ContextInvalidateCommand, allocator: std.mem.Allocator) void {
        freeOptional(allocator, self.lease_id);
        freeOptional(allocator, self.reason);
        self.* = undefined;
    }
};

pub const TaskExecuteCommand = struct {
    task_id: ?[]u8,
    prompt: []u8,
    d2d_payload: ?D2DPayload = null,

    pub fn deinit(self: *TaskExecuteCommand, allocator: std.mem.Allocator) void {
        freeOptional(allocator, self.task_id);
        allocator.free(self.prompt);
        if (self.d2d_payload) |*value| value.deinit(allocator);
        self.* = undefined;
    }
};

pub const TaskCancelCommand = struct {
    task_id: []u8,
    reason: ?[]u8,

    pub fn deinit(self: *TaskCancelCommand, allocator: std.mem.Allocator) void {
        allocator.free(self.task_id);
        freeOptional(allocator, self.reason);
        self.* = undefined;
    }
};

pub const ToolExecuteCommand = struct {
    call_id: []u8,
    tool_name: []u8,
    arguments_json: []u8,
    d2d_payload: ?D2DPayload = null,

    pub fn deinit(self: *ToolExecuteCommand, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        allocator.free(self.tool_name);
        allocator.free(self.arguments_json);
        if (self.d2d_payload) |*value| value.deinit(allocator);
        self.* = undefined;
    }
};

pub const CapabilityListCommand = struct {
    include_tools: bool = true,
    include_skills: bool = false,
    include_device_caps: bool = false,

    pub fn deinit(self: *CapabilityListCommand, allocator: std.mem.Allocator) void {
        _ = allocator;
        self.* = undefined;
    }
};

pub const CapabilityDescribeCommand = struct {
    name: []u8,

    pub fn deinit(self: *CapabilityDescribeCommand, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        self.* = undefined;
    }
};

pub const TaskAcceptedEvent = struct {
    task_id: []u8,

    pub fn deinit(self: *TaskAcceptedEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.task_id);
        self.* = undefined;
    }
};

pub const TaskProgressEvent = struct {
    task_id: []u8,
    status: []u8,
    percent: u8,
    message: ?[]u8 = null,

    pub fn deinit(self: *TaskProgressEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.task_id);
        allocator.free(self.status);
        freeOptional(allocator, self.message);
        self.* = undefined;
    }
};

pub const TaskResultEvent = struct {
    task_id: []u8,
    status: TaskResultStatus,
    output_text: ?[]u8 = null,
    structured_output: ?[]u8 = null,
    error_code: ?[]u8 = null,
    error_message: ?[]u8 = null,
    // Legacy wire adapters still translate the current message/error wire
    // fields into this canonical model in later tasks.

    pub fn deinit(self: *TaskResultEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.task_id);
        freeOptional(allocator, self.output_text);
        freeOptional(allocator, self.structured_output);
        freeOptional(allocator, self.error_code);
        freeOptional(allocator, self.error_message);
        self.* = undefined;
    }
};

pub const ToolAcceptedEvent = struct {
    call_id: []u8,

    pub fn deinit(self: *ToolAcceptedEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        self.* = undefined;
    }
};

pub const ToolProgressEvent = struct {
    call_id: []u8,
    status: []u8,
    percent: u8,
    message: ?[]u8 = null,

    pub fn deinit(self: *ToolProgressEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        allocator.free(self.status);
        freeOptional(allocator, self.message);
        self.* = undefined;
    }
};

pub const ToolOutputEvent = struct {
    call_id: []u8,
    output_text: ?[]u8 = null,
    structured_output: ?[]u8 = null,

    pub fn deinit(self: *ToolOutputEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        freeOptional(allocator, self.output_text);
        freeOptional(allocator, self.structured_output);
        self.* = undefined;
    }
};

pub const ToolResultEvent = struct {
    call_id: []u8,
    status: ToolResultStatus,
    output_text: ?[]u8 = null,
    structured_output: ?[]u8 = null,
    error_code: ?[]u8 = null,
    error_message: ?[]u8 = null,

    pub fn deinit(self: *ToolResultEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        freeOptional(allocator, self.output_text);
        freeOptional(allocator, self.structured_output);
        freeOptional(allocator, self.error_code);
        freeOptional(allocator, self.error_message);
        self.* = undefined;
    }
};

pub const CapabilityListResultEvent = struct {
    capabilities: []CapabilityDescriptor,

    pub fn deinit(self: *CapabilityListResultEvent, allocator: std.mem.Allocator) void {
        freeCapabilityDescriptors(allocator, self.capabilities);
        self.* = undefined;
    }
};

pub const CapabilityDescribeResultEvent = struct {
    capability: CapabilityDescriptor,

    pub fn deinit(self: *CapabilityDescribeResultEvent, allocator: std.mem.Allocator) void {
        self.capability.deinit(allocator);
        self.* = undefined;
    }
};

pub const ProtocolErrorEvent = struct {
    code: []u8,
    message: []u8,
    retryable: bool,
    related_id: ?[]u8 = null,
    details_json: ?[]u8 = null,

    pub fn deinit(self: *ProtocolErrorEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.code);
        allocator.free(self.message);
        freeOptional(allocator, self.related_id);
        freeOptional(allocator, self.details_json);
        self.* = undefined;
    }
};

pub const CommandPayload = union(CommandKind) {
    context_request: ContextRequestCommand,
    context_assign: ContextAssignCommand,
    context_invalidate: ContextInvalidateCommand,
    task_execute: TaskExecuteCommand,
    task_cancel: TaskCancelCommand,
    tool_execute: ToolExecuteCommand,
    capability_list: CapabilityListCommand,
    capability_describe: CapabilityDescribeCommand,

    pub fn deinit(self: *CommandPayload, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .context_request => |*value| value.deinit(allocator),
            .context_assign => |*value| value.deinit(allocator),
            .context_invalidate => |*value| value.deinit(allocator),
            .task_execute => |*value| value.deinit(allocator),
            .task_cancel => |*value| value.deinit(allocator),
            .tool_execute => |*value| value.deinit(allocator),
            .capability_list => |*value| value.deinit(allocator),
            .capability_describe => |*value| value.deinit(allocator),
        }
    }
};

pub const A2DCommand = struct {
    meta: CommandMeta,
    payload: CommandPayload,

    pub fn deinit(self: *A2DCommand, allocator: std.mem.Allocator) void {
        self.payload.deinit(allocator);
        self.meta.deinit(allocator);
        self.* = undefined;
    }

    pub fn initTaskExecute(
        allocator: std.mem.Allocator,
        message_id: []const u8,
        agent_id: []const u8,
        task_id: []const u8,
        prompt: []const u8,
        d2d_payload: ?D2DPayload,
    ) !A2DCommand {
        var meta = try initCommandMeta(allocator, message_id, agent_id);
        errdefer meta.deinit(allocator);

        var task_execute = TaskExecuteCommand{
            .task_id = try allocator.dupe(u8, task_id),
            .prompt = try allocator.dupe(u8, prompt),
            .d2d_payload = null,
        };
        errdefer task_execute.deinit(allocator);

        if (d2d_payload) |value| {
            task_execute.d2d_payload = try cloneD2DPayload(allocator, value);
        }

        const command = A2DCommand{
            .meta = meta,
            .payload = .{ .task_execute = task_execute },
        };
        return command;
    }
};

pub const BusinessEventPayload = union(EventKind) {
    task_accepted: TaskAcceptedEvent,
    task_progress: TaskProgressEvent,
    task_result: TaskResultEvent,
    tool_accepted: ToolAcceptedEvent,
    tool_progress: ToolProgressEvent,
    tool_output: ToolOutputEvent,
    tool_result: ToolResultEvent,
    capability_list_result: CapabilityListResultEvent,
    capability_describe_result: CapabilityDescribeResultEvent,
    protocol_error: ProtocolErrorEvent,

    pub fn deinit(self: *BusinessEventPayload, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .task_accepted => |*value| value.deinit(allocator),
            .task_progress => |*value| value.deinit(allocator),
            .task_result => |*value| value.deinit(allocator),
            .tool_accepted => |*value| value.deinit(allocator),
            .tool_progress => |*value| value.deinit(allocator),
            .tool_output => |*value| value.deinit(allocator),
            .tool_result => |*value| value.deinit(allocator),
            .capability_list_result => |*value| value.deinit(allocator),
            .capability_describe_result => |*value| value.deinit(allocator),
            .protocol_error => |*value| value.deinit(allocator),
        }
    }
};

pub const BusinessEvent = struct {
    meta: EventMeta,
    payload: BusinessEventPayload,

    pub fn deinit(self: *BusinessEvent, allocator: std.mem.Allocator) void {
        self.payload.deinit(allocator);
        self.meta.deinit(allocator);
        self.* = undefined;
    }

    pub fn clone(self: BusinessEvent, allocator: std.mem.Allocator) !BusinessEvent {
        var event = BusinessEvent{
            .meta = try self.meta.clone(allocator),
            .payload = undefined,
        };
        errdefer event.meta.deinit(allocator);

        event.payload = switch (self.payload) {
            .task_accepted => |value| .{ .task_accepted = .{
                .task_id = try allocator.dupe(u8, value.task_id),
            } },
            .task_progress => |value| .{ .task_progress = .{
                .task_id = try allocator.dupe(u8, value.task_id),
                .status = try allocator.dupe(u8, value.status),
                .percent = value.percent,
                .message = try dupeOptional(allocator, value.message),
            } },
            .task_result => |value| .{ .task_result = .{
                .task_id = try allocator.dupe(u8, value.task_id),
                .status = value.status,
                .output_text = try dupeOptional(allocator, value.output_text),
                .structured_output = try dupeOptional(allocator, value.structured_output),
                .error_code = try dupeOptional(allocator, value.error_code),
                .error_message = try dupeOptional(allocator, value.error_message),
            } },
            .tool_accepted => |value| .{ .tool_accepted = .{
                .call_id = try allocator.dupe(u8, value.call_id),
            } },
            .tool_progress => |value| .{ .tool_progress = .{
                .call_id = try allocator.dupe(u8, value.call_id),
                .status = try allocator.dupe(u8, value.status),
                .percent = value.percent,
                .message = try dupeOptional(allocator, value.message),
            } },
            .tool_output => |value| .{ .tool_output = .{
                .call_id = try allocator.dupe(u8, value.call_id),
                .output_text = try dupeOptional(allocator, value.output_text),
                .structured_output = try dupeOptional(allocator, value.structured_output),
            } },
            .tool_result => |value| .{ .tool_result = .{
                .call_id = try allocator.dupe(u8, value.call_id),
                .status = value.status,
                .output_text = try dupeOptional(allocator, value.output_text),
                .structured_output = try dupeOptional(allocator, value.structured_output),
                .error_code = try dupeOptional(allocator, value.error_code),
                .error_message = try dupeOptional(allocator, value.error_message),
            } },
            .capability_list_result => |value| blk: {
                const capabilities = try allocator.alloc(CapabilityDescriptor, value.capabilities.len);
                errdefer allocator.free(capabilities);
                var initialized: usize = 0;
                errdefer {
                    for (capabilities[0..initialized]) |*descriptor| descriptor.deinit(allocator);
                    allocator.free(capabilities);
                }
                for (value.capabilities, 0..) |descriptor, index| {
                    capabilities[index] = try descriptor.clone(allocator);
                    initialized += 1;
                }
                break :blk .{ .capability_list_result = .{ .capabilities = capabilities } };
            },
            .capability_describe_result => |value| .{ .capability_describe_result = .{
                .capability = try value.capability.clone(allocator),
            } },
            .protocol_error => |value| .{ .protocol_error = .{
                .code = try allocator.dupe(u8, value.code),
                .message = try allocator.dupe(u8, value.message),
                .retryable = value.retryable,
                .related_id = try dupeOptional(allocator, value.related_id),
                .details_json = try dupeOptional(allocator, value.details_json),
            } },
        };
        return event;
    }

    pub fn initTaskResult(
        allocator: std.mem.Allocator,
        message_id: []const u8,
        agent_id: []const u8,
        task_id: []const u8,
        status: TaskResultStatus,
        output_text: ?[]const u8,
        structured_output: ?[]const u8,
        error_code: ?[]const u8,
        error_message: ?[]const u8,
    ) !BusinessEvent {
        var meta = try initEventMeta(allocator, message_id, agent_id);
        errdefer meta.deinit(allocator);

        var task_result = TaskResultEvent{
            .task_id = try allocator.dupe(u8, task_id),
            .status = status,
            .output_text = null,
            .structured_output = null,
            .error_code = null,
            .error_message = null,
        };
        errdefer task_result.deinit(allocator);

        if (output_text) |value| {
            task_result.output_text = try allocator.dupe(u8, value);
        }
        if (structured_output) |value| {
            task_result.structured_output = try allocator.dupe(u8, value);
        }
        if (error_code) |value| {
            task_result.error_code = try allocator.dupe(u8, value);
        }
        if (error_message) |value| {
            task_result.error_message = try allocator.dupe(u8, value);
        }

        const event = BusinessEvent{
            .meta = meta,
            .payload = .{ .task_result = task_result },
        };
        return event;
    }
};

test "task execute command copies mutable fields and d2d payload" {
    const testing = std.testing;

    var message_id = [_]u8{ 'c', 'm', 'd', '-', '1' };
    var agent_id = [_]u8{ 'a', 'g', 'e', 'n', 't', '-', 'a' };
    var task_id = [_]u8{ 't', 'a', 's', 'k', '-', '1' };
    var prompt = [_]u8{ 'd', 'o', ' ', 't', 'h', 'e', ' ', 't', 'h', 'i', 'n', 'g' };
    var room_id = [_]u8{ '!', 'r', 'o', 'o', 'm', ':', 't', 'e', 's', 't' };
    var event_type = [_]u8{ 'm', '.', 'r', 'o', 'o', 'm', '.', 'm', 'e', 's', 's', 'a', 'g', 'e' };
    var content_json = [_]u8{ '{', '"', 'b', 'o', 'd', 'y', '"', ':', '"', 'h', 'i', '"', '}' };

    const d2d_payload = D2DPayload{
        .room_id = room_id[0..],
        .event_type = event_type[0..],
        .content_json = content_json[0..],
        .thread_id = null,
    };

    var command = try A2DCommand.initTaskExecute(
        testing.allocator,
        message_id[0..],
        agent_id[0..],
        task_id[0..],
        prompt[0..],
        d2d_payload,
    );
    defer command.deinit(testing.allocator);

    message_id[0] = 'C';
    agent_id[0] = 'A';
    task_id[0] = 'T';
    prompt[0] = 'D';
    room_id[0] = '?';
    event_type[0] = '?';
    content_json[1] = '!';

    try testing.expectEqualStrings("cmd-1", command.meta.message_id);
    try testing.expectEqualStrings("agent-a", command.meta.agent_id);

    switch (command.payload) {
        .task_execute => |payload| {
            try testing.expectEqualStrings("task-1", payload.task_id.?);
            try testing.expectEqualStrings("do the thing", payload.prompt);
            try testing.expect(payload.d2d_payload != null);
            try testing.expectEqualStrings("!room:test", payload.d2d_payload.?.room_id);
            try testing.expectEqualStrings("m.room.message", payload.d2d_payload.?.event_type);
            try testing.expectEqualStrings("{\"body\":\"hi\"}", payload.d2d_payload.?.content_json);
        },
        else => unreachable,
    }
}

test "task result event copies mutable fields and error details" {
    const testing = std.testing;

    var event_id = [_]u8{ 'e', 'v', 't', '-', '1' };
    var agent_id = [_]u8{ 'a', 'g', 'e', 'n', 't', '-', 'a' };
    var task_id = [_]u8{ 't', 'a', 's', 'k', '-', '1' };
    var output_text = [_]u8{ 's', 't', 'i', 'l', 'l', ' ', 'w', 'o', 'r', 'k', 'i', 'n', 'g' };
    var structured_output = [_]u8{ '{', '"', 's', 't', 'e', 'p', '"', ':', '1', '}' };
    var error_code = [_]u8{ 'E', '_', 'T', 'A', 'S', 'K' };
    var error_message = [_]u8{ 'b', 'o', 'o', 'm' };

    var event = try BusinessEvent.initTaskResult(
        testing.allocator,
        event_id[0..],
        agent_id[0..],
        task_id[0..],
        .failed,
        output_text[0..],
        structured_output[0..],
        error_code[0..],
        error_message[0..],
    );
    defer event.deinit(testing.allocator);

    event_id[0] = 'E';
    agent_id[0] = 'A';
    task_id[0] = 'T';
    output_text[0] = 'S';
    structured_output[1] = '!';
    error_code[0] = 'X';
    error_message[0] = 'B';

    try testing.expectEqualStrings("evt-1", event.meta.message_id);
    try testing.expectEqualStrings("agent-a", event.meta.agent_id);

    switch (event.payload) {
        .task_result => |payload| {
            try testing.expectEqual(TaskResultStatus.failed, payload.status);
            try testing.expectEqualStrings("task-1", payload.task_id);
            try testing.expectEqualStrings("still working", payload.output_text.?);
            try testing.expectEqualStrings("{\"step\":1}", payload.structured_output.?);
            try testing.expectEqualStrings("E_TASK", payload.error_code.?);
            try testing.expectEqualStrings("boom", payload.error_message.?);
        },
        else => unreachable,
    }
}
