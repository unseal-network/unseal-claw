//! A2D (Agent-to-Device) protocol types and JSON helpers.
//!
//! These are the on-wire schemas for `io.unseal.a2d` to-device events between
//! the cloud agent (`unseal-agents`) and device execution nodes.
//!
//! Source of truth: packages/common/src/schemas/a2d.ts in unseal-agents repo.
//! Status: Cloud-aligned device-side parser for the runtime contract.
//!
//! All messages share the outer envelope:
//!   { "msgtype": "<subtype>", "content": { ... } }
//!
//! The full reception envelope wraps this as:
//!   { "type": "io.unseal.a2d", "room_id": "!...", "content": { msgtype, content } }
//!
//! context.assign full wire format (content sub-object):
//!   { "agent": { "id", "apiKey", "baseUrl", "provider", "model" },
//!     "soul": "<system prompt>",
//!     "sts": { "credentials": { "accessKeyId", "secretAccessKey",
//!                                "sessionToken", "expiration" },
//!              "s3Config": { "endpoint", "region", "bucket", "prefix" } },
//!     "expires_at": "<ISO8601>" }
//!
//! task.execute and tool.execute preserve optional room-event metadata via
//! `d2d_payload`:
//!   { "room_id": "!...", "event_type": "m.room.message", "content": {...} }

const std = @import("std");

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn dupeOptionalString(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |s| {
        if (s.len == 0) return null;
        return try allocator.dupe(u8, s);
    }
    return null;
}

pub const D2DPayload = struct {
    room_id: []u8,
    event_type: []u8,
    content_json: []u8,

    pub fn deinit(self: *D2DPayload, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

fn parseD2DPayloadValue(allocator: std.mem.Allocator, value: std.json.Value) !D2DPayload {
    const obj = switch (value) {
        .object => |o| o,
        else => return error.InvalidD2DPayload,
    };

    const room_id_raw = getStringField(obj, "room_id") orelse getStringField(obj, "roomId") orelse return error.MissingD2DRoomId;
    const event_type_raw = getStringField(obj, "event_type") orelse getStringField(obj, "eventType") orelse return error.MissingD2DEventType;
    const content_value = obj.get("content") orelse obj.get("content_json") orelse return error.MissingD2DContent;

    const room_id = try allocator.dupe(u8, room_id_raw);
    errdefer allocator.free(room_id);
    const event_type = try allocator.dupe(u8, event_type_raw);
    errdefer allocator.free(event_type);

    const content_json = switch (content_value) {
        .string => |s| try allocator.dupe(u8, s),
        else => try std.json.Stringify.valueAlloc(allocator, content_value, .{}),
    };
    errdefer allocator.free(content_json);

    return .{
        .room_id = room_id,
        .event_type = event_type,
        .content_json = content_json,
    };
}

pub fn parseD2DPayload(allocator: std.mem.Allocator, json: []const u8) !D2DPayload {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
    return parseD2DPayloadValue(allocator, parsed.value);
}

// ---------------------------------------------------------------------------
// Inbound: task.execute (Cloud Agent → Device)
// ---------------------------------------------------------------------------

/// Parsed content of a `task.execute` message.
/// `task_id` is optional — if absent, the device should generate one.
pub const TaskExecuteContent = struct {
    task_id: ?[]u8, // owned, optional UUID
    prompt: []u8, // owned, required natural-language description
    d2d_payload: ?D2DPayload, // owned, optional room-event metadata

    pub fn deinit(self: *TaskExecuteContent, allocator: std.mem.Allocator) void {
        if (self.task_id) |tid| allocator.free(tid);
        allocator.free(self.prompt);
        if (self.d2d_payload) |*payload| payload.deinit(allocator);
    }
};

/// Parse the `content` sub-object of a `task.execute` envelope.
/// Input: the inner content JSON `{"taskId":"...","prompt":"...","d2d_payload":{...}}`.
/// Returns owned `TaskExecuteContent`; caller must call `.deinit()`.
pub fn parseTaskExecuteContent(allocator: std.mem.Allocator, json: []const u8) !TaskExecuteContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidTaskExecuteContent,
    };

    const prompt_raw = getStringField(obj, "prompt") orelse return error.MissingPrompt;
    const prompt = try allocator.dupe(u8, prompt_raw);
    errdefer allocator.free(prompt);

    const task_id_raw = getStringField(obj, "taskId") orelse getStringField(obj, "task_id");
    const task_id: ?[]u8 = if (task_id_raw) |tid| try allocator.dupe(u8, tid) else null;
    errdefer if (task_id) |tid| allocator.free(tid);

    const d2d_payload: ?D2DPayload = if (obj.get("d2d_payload")) |payload_value|
        try parseD2DPayloadValue(allocator, payload_value)
    else
        null;
    errdefer if (d2d_payload) |*payload| payload.deinit(allocator);

    return TaskExecuteContent{
        .task_id = task_id,
        .prompt = prompt,
        .d2d_payload = d2d_payload,
    };
}

// ---------------------------------------------------------------------------
// Inbound: context.assign (Cloud Agent → Device)
// ---------------------------------------------------------------------------

/// AWS STS temporary credentials delivered in `context.assign`.
/// Used by the device for S3 file-transfer operations.
pub const StsCredentials = struct {
    access_key_id: []u8, // owned
    secret_access_key: []u8, // owned
    session_token: []u8, // owned
    expiration: []u8, // owned, ISO8601 string

    pub fn deinit(self: *StsCredentials, allocator: std.mem.Allocator) void {
        allocator.free(self.access_key_id);
        allocator.free(self.secret_access_key);
        allocator.free(self.session_token);
        allocator.free(self.expiration);
    }
};

/// S3 bucket config delivered alongside STS credentials.
pub const S3Config = struct {
    endpoint: []u8, // owned
    region: []u8, // owned
    bucket: []u8, // owned
    prefix: []u8, // owned

    pub fn deinit(self: *S3Config, allocator: std.mem.Allocator) void {
        allocator.free(self.endpoint);
        allocator.free(self.region);
        allocator.free(self.bucket);
        allocator.free(self.prefix);
    }
};

/// STS payload: credentials + S3 config.
pub const StsPayload = struct {
    credentials: StsCredentials,
    s3_config: S3Config,

    pub fn deinit(self: *StsPayload, allocator: std.mem.Allocator) void {
        self.credentials.deinit(allocator);
        self.s3_config.deinit(allocator);
    }
};

/// Parsed content of a `context.assign` message.
/// Delivers LLM credentials, system prompt, and STS/S3 config to the device.
pub const ContextAssignContent = struct {
    agent_id: []u8, // owned — agent.id
    api_key: ?[]u8, // owned — agent.apiKey, normalized to null when empty
    base_url: ?[]u8, // owned — agent.baseUrl, normalized to null when empty
    provider: []u8, // owned — agent.provider
    model: []u8, // owned — agent.model
    soul: ?[]u8, // owned, optional system prompt
    sts: ?StsPayload, // owned, optional STS+S3 credentials for file transfer
    expires_at_ms: i64, // milliseconds since epoch (from expires_at ISO8601)

    pub fn deinit(self: *ContextAssignContent, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_id);
        if (self.api_key) |s| allocator.free(s);
        if (self.base_url) |s| allocator.free(s);
        allocator.free(self.provider);
        allocator.free(self.model);
        if (self.soul) |s| allocator.free(s);
        if (self.sts) |*s| s.deinit(allocator);
    }
};

/// Parse the `content` sub-object of a `context.assign` envelope.
/// Input: full content_json of the context.assign message.
/// Returns owned `ContextAssignContent`; caller must call `.deinit()`.
/// Parse an ISO 8601 datetime string (e.g. "2026-04-05T12:00:00Z") to
/// milliseconds since Unix epoch.  Only handles the common UTC format
/// produced by the cloud agent.  Returns error.InvalidIso8601 if the
/// string cannot be parsed.
fn parseIso8601ToMs(s: []const u8) !i64 {
    // Minimum expected: "YYYY-MM-DDTHH:MM:SSZ" = 20 chars
    if (s.len < 20) return error.InvalidIso8601;
    const year = std.fmt.parseInt(i32, s[0..4], 10) catch return error.InvalidIso8601;
    const month = std.fmt.parseInt(u8, s[5..7], 10) catch return error.InvalidIso8601;
    const day = std.fmt.parseInt(u8, s[8..10], 10) catch return error.InvalidIso8601;
    const hour = std.fmt.parseInt(u8, s[11..13], 10) catch return error.InvalidIso8601;
    const minute = std.fmt.parseInt(u8, s[14..16], 10) catch return error.InvalidIso8601;
    const second = std.fmt.parseInt(u8, s[17..19], 10) catch return error.InvalidIso8601;

    // Days since Unix epoch using a simple Gregorian calendar computation.
    // Based on the civil date algorithm by Howard Hinnant (public domain).
    const y: i64 = if (month <= 2) year - 1 else year;
    const era: i64 = @divFloor(y, 400);
    const yoe: i64 = y - era * 400; // [0, 399]
    const m: i64 = month;
    const doy: i64 = @divFloor((153 * (if (m > 2) m - 3 else m + 9) + 2), 5) + day - 1;
    const doe: i64 = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days: i64 = era * 146097 + doe - 719468;

    const unix_s: i64 = days * 86400 + @as(i64, hour) * 3600 + @as(i64, minute) * 60 + @as(i64, second);
    return unix_s * 1000;
}

pub fn parseContextAssignContent(allocator: std.mem.Allocator, content_json: []const u8) !ContextAssignContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidContextAssignContent,
    };

    // Support both top-level fields (legacy) and nested agent object (current).
    const agent_obj: ?std.json.ObjectMap = if (obj.get("agent")) |a|
        switch (a) {
            .object => |o| o,
            else => null,
        }
    else
        null;

    const agent_id_raw = if (agent_obj) |ao| getStringField(ao, "id") orelse getStringField(obj, "agentId") else getStringField(obj, "agentId");
    const agent_id = try allocator.dupe(u8, agent_id_raw orelse return error.MissingAgentId);
    errdefer allocator.free(agent_id);

    // Try agent sub-object first, then fall back to top-level.
    const api_key_raw = if (agent_obj) |ao| getStringField(ao, "apiKey") orelse getStringField(obj, "apiKey") else getStringField(obj, "apiKey");
    const base_url_raw = if (agent_obj) |ao| getStringField(ao, "baseUrl") orelse getStringField(obj, "baseUrl") else getStringField(obj, "baseUrl");
    const provider_raw = if (agent_obj) |ao| getStringField(ao, "provider") orelse getStringField(obj, "provider") else getStringField(obj, "provider");
    const model_raw = if (agent_obj) |ao| getStringField(ao, "model") orelse getStringField(obj, "model") else getStringField(obj, "model");

    const api_key = try dupeOptionalString(allocator, api_key_raw);
    errdefer if (api_key) |s| allocator.free(s);
    const base_url = try dupeOptionalString(allocator, base_url_raw);
    errdefer if (base_url) |s| allocator.free(s);
    const provider = try allocator.dupe(u8, provider_raw orelse return error.MissingProvider);
    errdefer allocator.free(provider);
    const model = try allocator.dupe(u8, model_raw orelse return error.MissingModel);
    errdefer allocator.free(model);

    const soul: ?[]u8 = if (obj.get("soul")) |sv| switch (sv) {
        .string => |s| try allocator.dupe(u8, s),
        else => null,
    } else null;
    errdefer if (soul) |s| allocator.free(s);

    // Parse optional sts payload: { credentials: {...}, s3Config: {...} }
    const sts: ?StsPayload = blk: {
        const sts_val = obj.get("sts") orelse break :blk null;
        const sts_obj = switch (sts_val) {
            .object => |o| o,
            else => break :blk null,
        };
        const creds_val = sts_obj.get("credentials") orelse break :blk null;
        const creds_obj = switch (creds_val) {
            .object => |o| o,
            else => break :blk null,
        };
        const s3_val = sts_obj.get("s3Config") orelse break :blk null;
        const s3_obj = switch (s3_val) {
            .object => |o| o,
            else => break :blk null,
        };

        const access_key_id = try allocator.dupe(u8, getStringField(creds_obj, "accessKeyId") orelse "");
        errdefer allocator.free(access_key_id);
        const secret_access_key = try allocator.dupe(u8, getStringField(creds_obj, "secretAccessKey") orelse "");
        errdefer allocator.free(secret_access_key);
        const session_token = try allocator.dupe(u8, getStringField(creds_obj, "sessionToken") orelse "");
        errdefer allocator.free(session_token);
        const expiration = try allocator.dupe(u8, getStringField(creds_obj, "expiration") orelse "");
        errdefer allocator.free(expiration);

        const endpoint = try allocator.dupe(u8, getStringField(s3_obj, "endpoint") orelse "");
        errdefer allocator.free(endpoint);
        const region = try allocator.dupe(u8, getStringField(s3_obj, "region") orelse "");
        errdefer allocator.free(region);
        const bucket = try allocator.dupe(u8, getStringField(s3_obj, "bucket") orelse "");
        errdefer allocator.free(bucket);
        const prefix = try allocator.dupe(u8, getStringField(s3_obj, "prefix") orelse "");
        errdefer allocator.free(prefix);

        break :blk StsPayload{
            .credentials = StsCredentials{
                .access_key_id = access_key_id,
                .secret_access_key = secret_access_key,
                .session_token = session_token,
                .expiration = expiration,
            },
            .s3_config = S3Config{
                .endpoint = endpoint,
                .region = region,
                .bucket = bucket,
                .prefix = prefix,
            },
        };
    };
    errdefer if (sts) |*s| {
        var mut_s = s;
        mut_s.deinit(allocator);
    };

    // expires_at: accept either integer (unix ms) or ISO8601 string.
    const expires_at_ms: i64 = blk: {
        const ev = obj.get("expires_at") orelse break :blk 0;
        switch (ev) {
            .integer => |i| break :blk i,
            .string => |s| break :blk parseIso8601ToMs(s) catch 0,
            else => break :blk 0,
        }
    };

    return ContextAssignContent{
        .agent_id = agent_id,
        .api_key = api_key,
        .base_url = base_url,
        .provider = provider,
        .model = model,
        .soul = soul,
        .sts = sts,
        .expires_at_ms = expires_at_ms,
    };
}

// ---------------------------------------------------------------------------
// Inbound: tool.execute (Cloud Agent → Device)
// ---------------------------------------------------------------------------

/// Parsed content of a `tool.execute` message.
pub const ToolExecuteContent = struct {
    call_id: []u8,
    tool_name: []u8,
    arguments_json: []u8,
    d2d_payload: ?D2DPayload,

    pub fn deinit(self: *ToolExecuteContent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        allocator.free(self.tool_name);
        allocator.free(self.arguments_json);
        if (self.d2d_payload) |*payload| payload.deinit(allocator);
    }
};

/// Parse the `content` sub-object of a `tool.execute` envelope.
pub fn parseToolExecuteContent(allocator: std.mem.Allocator, json: []const u8) !ToolExecuteContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidToolExecuteContent,
    };

    const call_id_raw = getStringField(obj, "callId") orelse getStringField(obj, "call_id") orelse return error.MissingCallId;
    const tool_name_raw = getStringField(obj, "toolName") orelse getStringField(obj, "tool_name") orelse return error.MissingToolName;
    const arguments_value = obj.get("arguments") orelse obj.get("arguments_json") orelse return error.MissingToolArguments;

    const call_id = try allocator.dupe(u8, call_id_raw);
    errdefer allocator.free(call_id);
    const tool_name = try allocator.dupe(u8, tool_name_raw);
    errdefer allocator.free(tool_name);

    const arguments_json = switch (arguments_value) {
        .string => |s| try allocator.dupe(u8, s),
        else => try std.json.Stringify.valueAlloc(allocator, arguments_value, .{}),
    };
    errdefer allocator.free(arguments_json);

    const d2d_payload: ?D2DPayload = if (obj.get("d2d_payload")) |payload_value|
        try parseD2DPayloadValue(allocator, payload_value)
    else
        null;
    errdefer if (d2d_payload) |*payload| payload.deinit(allocator);

    return .{
        .call_id = call_id,
        .tool_name = tool_name,
        .arguments_json = arguments_json,
        .d2d_payload = d2d_payload,
    };
}

// ---------------------------------------------------------------------------
// Outbound: task.result (Device → Cloud Agent)
// ---------------------------------------------------------------------------

pub const TaskResultStatus = enum {
    completed,
    failed,
};

pub const TaskResultContent = struct {
    task_id: []const u8,
    status: TaskResultStatus,
    message: ?[]const u8, // on success
    err: ?[]const u8, // on failure (field name is "error" on wire)
};

/// Serialize a `task.result` outbound message to JSON.
/// Returns an owned string; caller must free.
/// Produces: `{"msgtype":"task.result","content":{...}}`
pub fn serializeTaskResult(allocator: std.mem.Allocator, content: TaskResultContent) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    const w = buf.writer(allocator);

    const status_str: []const u8 = switch (content.status) {
        .completed => "completed",
        .failed => "failed",
    };

    try w.print("{{\"msgtype\":\"task.result\",\"content\":{{\"task_id\":{f},\"status\":{f}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(status_str, .{}),
    });
    if (content.message) |msg| {
        try w.print(",\"message\":{f}", .{std.json.fmt(msg, .{})});
    }
    if (content.err) |e| {
        try w.print(",\"error\":{f}", .{std.json.fmt(e, .{})});
    }
    try w.writeAll("}}");

    return buf.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// Outbound: context.request (Device → Cloud Agent)
// ---------------------------------------------------------------------------

/// Serialize a `context.request` outbound message.
/// `reason` is optional (e.g. "initial", "expired").
/// Returns owned JSON string; caller must free.
pub fn serializeContextRequest(allocator: std.mem.Allocator, reason: ?[]const u8) ![]u8 {
    if (reason) |r| {
        return std.fmt.allocPrint(
            allocator,
            "{{\"msgtype\":\"context.request\",\"content\":{{\"reason\":{f}}}}}",
            .{std.json.fmt(r, .{})},
        );
    }
    return allocator.dupe(u8,
        \\{"msgtype":"context.request","content":{}}
    );
}

// ---------------------------------------------------------------------------
// Outbound: task.progress (Device → Cloud Agent)
// ---------------------------------------------------------------------------

pub const TaskProgressContent = struct {
    task_id: []const u8,
    status: []const u8, // "pending", "running", "paused", "retrying"
    percent: u8, // 0-100
    message: ?[]const u8,
};

/// Serialize a `task.progress` outbound message to JSON.
/// Returns owned JSON; caller must free.
pub fn serializeTaskProgress(allocator: std.mem.Allocator, content: TaskProgressContent) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    const w = buf.writer(allocator);

    try w.print("{{\"msgtype\":\"task.progress\",\"content\":{{\"task_id\":{f},\"status\":{f},\"progress\":{{\"percent\":{d}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(content.status, .{}),
        content.percent,
    });
    if (content.message) |msg| {
        try w.print(",\"message\":{f}", .{std.json.fmt(msg, .{})});
    }
    try w.writeAll("}}}}");

    return buf.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// A2D envelope parsing — top-level dispatcher
// ---------------------------------------------------------------------------

pub const A2DMsgtype = enum {
    task_execute,
    tool_execute,
    task_result,
    task_forward,
    task_progress,
    context_request,
    context_assign,
    unknown,
};

/// Parse the outer `msgtype` from an A2D content JSON blob.
/// Returns the enum variant for routing; does not allocate.
pub fn parseMsgtype(content_json: []const u8) A2DMsgtype {
    // Fast path: scan for "msgtype" without full JSON parse.
    const needle = "\"msgtype\"";
    const idx = std.mem.indexOf(u8, content_json, needle) orelse return .unknown;
    const after = content_json[idx + needle.len ..];
    // Skip whitespace and colon.
    var i: usize = 0;
    while (i < after.len and (after[i] == ' ' or after[i] == ':' or after[i] == '\t')) : (i += 1) {}
    if (i >= after.len or after[i] != '"') return .unknown;
    i += 1; // skip opening quote
    const start = i;
    while (i < after.len and after[i] != '"') : (i += 1) {}
    const value = after[start..i];

    if (std.mem.eql(u8, value, "task.execute")) return .task_execute;
    if (std.mem.eql(u8, value, "tool.execute")) return .tool_execute;
    if (std.mem.eql(u8, value, "task.result")) return .task_result;
    if (std.mem.eql(u8, value, "task.forward")) return .task_forward;
    if (std.mem.eql(u8, value, "task.progress")) return .task_progress;
    if (std.mem.eql(u8, value, "context.request")) return .context_request;
    if (std.mem.eql(u8, value, "context.assign")) return .context_assign;
    return .unknown;
}

/// Extract the inner `content` object from an A2D envelope JSON.
/// Supports both the wrapping envelope format:
///   `{"msgtype":"...","content":{...}}`
/// and the legacy flat format (msgtype at top level with fields inline).
/// Returns owned JSON string of the inner content; caller must free.
pub fn extractInnerContent(allocator: std.mem.Allocator, content_json: []const u8) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    if (obj.get("content")) |content_val| {
        // Re-stringify the inner content sub-object.
        return try std.json.Stringify.valueAlloc(allocator, content_val, .{});
    }
    // Legacy: the whole object is the content.
    return allocator.dupe(u8, content_json);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "parseMsgtype: task.execute" {
    try std.testing.expectEqual(A2DMsgtype.task_execute, parseMsgtype(
        \\{"msgtype":"task.execute","content":{"prompt":"hello"}}
    ));
}

test "parseMsgtype: context.assign" {
    try std.testing.expectEqual(A2DMsgtype.context_assign, parseMsgtype(
        \\{"msgtype":"context.assign","content":{}}
    ));
}

test "parseMsgtype: unknown" {
    try std.testing.expectEqual(A2DMsgtype.unknown, parseMsgtype(
        \\{"msgtype":"something.else"}
    ));
}

test "parseMsgtype: missing msgtype" {
    try std.testing.expectEqual(A2DMsgtype.unknown, parseMsgtype(
        \\{"foo":"bar"}
    ));
}

test "parseTaskExecuteContent: prompt and taskId" {
    const json =
        \\{"taskId":"abc-123","prompt":"Run the tests"}
    ;
    var c = try parseTaskExecuteContent(std.testing.allocator, json);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("abc-123", c.task_id.?);
    try std.testing.expectEqualStrings("Run the tests", c.prompt);
}

test "parseTaskExecuteContent: no taskId" {
    const json =
        \\{"prompt":"just a prompt"}
    ;
    var c = try parseTaskExecuteContent(std.testing.allocator, json);
    defer c.deinit(std.testing.allocator);
    try std.testing.expect(c.task_id == null);
    try std.testing.expectEqualStrings("just a prompt", c.prompt);
}

test "serializeTaskResult: completed" {
    const content = TaskResultContent{
        .task_id = "task-1",
        .status = .completed,
        .message = "All tests passed.",
        .err = null,
    };
    const json = try serializeTaskResult(std.testing.allocator, content);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "task.result") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "completed") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "All tests passed.") != null);
}

test "serializeTaskResult: failed with error" {
    const content = TaskResultContent{
        .task_id = "task-2",
        .status = .failed,
        .message = null,
        .err = "build failed",
    };
    const json = try serializeTaskResult(std.testing.allocator, content);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "failed") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "build failed") != null);
}

test "serializeContextRequest: with reason" {
    const json = try serializeContextRequest(std.testing.allocator, "initial");
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "context.request") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "initial") != null);
}

test "serializeContextRequest: no reason" {
    const json = try serializeContextRequest(std.testing.allocator, null);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "context.request") != null);
}

test "serializeTaskProgress: with message" {
    const content = TaskProgressContent{
        .task_id = "task-3",
        .status = "running",
        .percent = 50,
        .message = "halfway done",
    };
    const json = try serializeTaskProgress(std.testing.allocator, content);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "task.progress") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "50") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "halfway done") != null);
}

test "extractInnerContent: envelope format" {
    const json =
        \\{"msgtype":"task.execute","content":{"prompt":"hello","taskId":"x"}}
    ;
    const inner = try extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    try std.testing.expect(std.mem.indexOf(u8, inner, "prompt") != null);
    try std.testing.expect(std.mem.indexOf(u8, inner, "taskId") != null);
}

test "extractInnerContent: legacy flat format" {
    const json =
        \\{"msgtype":"task.execute","prompt":"hello","taskId":"x"}
    ;
    const inner = try extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    try std.testing.expect(std.mem.indexOf(u8, inner, "msgtype") != null);
}

test "parseContextAssignContent: nested agent object" {
    const json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"@agent:test","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"anthropic","model":"claude-3"},"soul":"Be helpful.","expires_at":9999999999}}
    ;
    // Extract inner content first.
    const inner = try extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    var c = try parseContextAssignContent(std.testing.allocator, inner);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("@agent:test", c.agent_id);
    try std.testing.expectEqualStrings("sk-test", c.api_key.?);
    try std.testing.expectEqualStrings("https://api.example.com", c.base_url.?);
    try std.testing.expectEqualStrings("anthropic", c.provider);
    try std.testing.expectEqualStrings("claude-3", c.model);
    try std.testing.expectEqualStrings("Be helpful.", c.soul.?);
    try std.testing.expectEqual(@as(i64, 9999999999), c.expires_at_ms);
    try std.testing.expect(c.sts == null); // no sts in this payload
}

test "parseContextAssignContent: full wire format with sts" {
    // Mirrors exact wire format sent by unseal-agents handleContextRequest.
    const json =
        \\{"agent":{"id":"@agent:unseal.network","apiKey":"sk-live","baseUrl":"https://api.anthropic.com","provider":"anthropic","model":"claude-opus-4-5"},"soul":"You are a helpful assistant.","sts":{"credentials":{"accessKeyId":"ASIA123","secretAccessKey":"secret456","sessionToken":"token789","expiration":"2026-04-05T13:00:00Z"},"s3Config":{"endpoint":"https://s3.us-east-1.amazonaws.com","region":"us-east-1","bucket":"unseal-files","prefix":"uploads/"}},"expires_at":"2026-04-05T13:00:00Z"}
    ;
    var c = try parseContextAssignContent(std.testing.allocator, json);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("@agent:unseal.network", c.agent_id);
    try std.testing.expectEqualStrings("sk-live", c.api_key.?);
    try std.testing.expectEqualStrings("https://api.anthropic.com", c.base_url.?);
    try std.testing.expectEqualStrings("anthropic", c.provider);
    try std.testing.expectEqualStrings("claude-opus-4-5", c.model);
    try std.testing.expectEqualStrings("You are a helpful assistant.", c.soul.?);
    try std.testing.expect(c.sts != null);
    const sts = c.sts.?;
    try std.testing.expectEqualStrings("ASIA123", sts.credentials.access_key_id);
    try std.testing.expectEqualStrings("secret456", sts.credentials.secret_access_key);
    try std.testing.expectEqualStrings("token789", sts.credentials.session_token);
    try std.testing.expectEqualStrings("2026-04-05T13:00:00Z", sts.credentials.expiration);
    try std.testing.expectEqualStrings("us-east-1", sts.s3_config.region);
    try std.testing.expectEqualStrings("unseal-files", sts.s3_config.bucket);
    try std.testing.expectEqualStrings("uploads/", sts.s3_config.prefix);
    // expires_at parsed from ISO8601 must be nonzero
    try std.testing.expect(c.expires_at_ms > 0);
}

test "parseIso8601ToMs: known UTC timestamp" {
    // 2024-01-01T00:00:00Z = Unix epoch 1704067200s = 1704067200000 ms
    const ms = try parseIso8601ToMs("2024-01-01T00:00:00Z");
    try std.testing.expectEqual(@as(i64, 1704067200000), ms);
}

test "parseIso8601ToMs: Unix epoch" {
    // 1970-01-01T00:00:00Z = 0 ms
    const ms = try parseIso8601ToMs("1970-01-01T00:00:00Z");
    try std.testing.expectEqual(@as(i64, 0), ms);
}

test "parseIso8601ToMs: invalid string returns error" {
    const result = parseIso8601ToMs("not-a-date");
    try std.testing.expectError(error.InvalidIso8601, result);
}

test "parseContextAssignContent: expires_at as ISO8601 string" {
    // 2024-01-01T00:00:00Z
    const json =
        \\{"agentId":"@agent:iso","apiKey":"sk-iso","provider":"openai","model":"gpt-4","expires_at":"2024-01-01T00:00:00Z"}
    ;
    var c = try parseContextAssignContent(std.testing.allocator, json);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("@agent:iso", c.agent_id);
    try std.testing.expectEqualStrings("sk-iso", c.api_key.?);
    try std.testing.expect(c.base_url == null);
    try std.testing.expectEqual(@as(i64, 1704067200000), c.expires_at_ms);
}

test "parseMsgtype: tool.execute" {
    try std.testing.expectEqual(A2DMsgtype.tool_execute, parseMsgtype(
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"shell","arguments":{}}}
    ));
}

test "parseD2DPayload extracts room event core" {
    const json =
        \\{"room_id":"!room:test","event_type":"m.room.message","content":{"msgtype":"m.text","body":"done"}}
    ;
    var payload = try parseD2DPayload(std.testing.allocator, json);
    defer payload.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("!room:test", payload.room_id);
    try std.testing.expectEqualStrings("m.room.message", payload.event_type);
    try std.testing.expect(std.mem.indexOf(u8, payload.content_json, "m.text") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.content_json, "done") != null);
}

test "parseTaskExecuteContent preserves optional d2d payload" {
    const json =
        \\{"taskId":"task-1","prompt":"run","d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":{"msgtype":"m.text","body":"done"}}}
    ;
    var content = try parseTaskExecuteContent(std.testing.allocator, json);
    defer content.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("task-1", content.task_id.?);
    try std.testing.expectEqualStrings("run", content.prompt);
    try std.testing.expect(content.d2d_payload != null);
}

test "parseToolExecuteContent parses call and optional d2d payload" {
    const json =
        \\{"callId":"call-1","toolName":"shell","arguments":{"command":"pwd"},"d2d_payload":{"room_id":"!room:test","event_type":"m.room.message","content":{"msgtype":"m.text","body":"done"}}}
    ;
    var content = try parseToolExecuteContent(std.testing.allocator, json);
    defer content.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("call-1", content.call_id);
    try std.testing.expectEqualStrings("shell", content.tool_name);
    try std.testing.expect(std.mem.indexOf(u8, content.arguments_json, "pwd") != null);
    try std.testing.expect(content.d2d_payload != null);
}

test "parseContextAssignContent keeps agent id and normalizes empty api key and base url" {
    const json =
        \\{"agent":{"id":"@agent:test","apiKey":"","baseUrl":"","provider":"openai","model":"gpt-4.1"},"soul":"You are local","sts":{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T12:00:00Z"},"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/@agent:test/"}},"expires_at":"2026-04-07T12:00:00Z"}
    ;

    var content = try parseContextAssignContent(std.testing.allocator, json);
    defer content.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("@agent:test", content.agent_id);
    try std.testing.expect(content.api_key == null);
    try std.testing.expect(content.base_url == null);
    try std.testing.expectEqualStrings("openai", content.provider);
    try std.testing.expectEqualStrings("gpt-4.1", content.model);
    try std.testing.expectEqualStrings("You are local", content.soul.?);
    try std.testing.expect(content.sts != null);
}
