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

    pub fn deinit(self: *TaskExecuteCommand, allocator: std.mem.Allocator) void {
        freeOptional(allocator, self.task_id);
        allocator.free(self.prompt);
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

    pub fn deinit(self: *ToolExecuteCommand, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        allocator.free(self.tool_name);
        allocator.free(self.arguments_json);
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
    ) !A2DCommand {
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

        var payload = TaskExecuteCommand{
            .task_id = try allocator.dupe(u8, task_id),
            .prompt = try allocator.dupe(u8, prompt),
        };
        errdefer payload.deinit(allocator);

        return .{
            .meta = meta,
            .payload = .{ .task_execute = payload },
        };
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

        var payload = TaskResultEvent{
            .task_id = try allocator.dupe(u8, task_id),
            .status = status,
            .output_text = try dupeOptional(allocator, output_text),
            .structured_output = try dupeOptional(allocator, structured_output),
            .error_code = try dupeOptional(allocator, error_code),
            .error_message = try dupeOptional(allocator, error_message),
        };
        errdefer payload.deinit(allocator);

        return .{
            .meta = meta,
            .payload = .{ .task_result = payload },
        };
    }
};

test "task execute command owns prompt and task id" {
    const testing = std.testing;

    var command = try A2DCommand.initTaskExecute(testing.allocator, "cmd-1", "agent-a", "task-1", "do the thing");
    defer command.deinit(testing.allocator);

    try testing.expectEqualStrings("cmd-1", command.meta.message_id);
    try testing.expectEqualStrings("agent-a", command.meta.agent_id);

    switch (command.payload) {
        .task_execute => |payload| {
            try testing.expectEqualStrings("task-1", payload.task_id.?);
            try testing.expectEqualStrings("do the thing", payload.prompt);
        },
        else => unreachable,
    }
}

test "task result event owns output text and error details" {
    const testing = std.testing;

    var event = try BusinessEvent.initTaskResult(
        testing.allocator,
        "evt-1",
        "agent-a",
        "task-1",
        .failed,
        "still working",
        "{\"step\":1}",
        "E_TASK",
        "boom",
    );
    defer event.deinit(testing.allocator);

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
