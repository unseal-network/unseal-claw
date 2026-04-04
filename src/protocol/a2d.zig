//! A2D (Agent-to-Device) protocol types and JSON helpers.
//!
//! These are the on-wire schemas for `io.unseal.a2d` to-device events between
//! the cloud agent (`unseal-agents`) and device execution nodes.
//!
//! Source of truth: `docs/unseal/a2d-protocol.md`.
//! Status: Current — matches deployed cloud agent implementation.
//!
//! All messages share the outer envelope:
//!   { "msgtype": "<subtype>", "content": { ... } }
//! (optional `room_id` field at top level for newer cloud agent versions)

const std = @import("std");

// ---------------------------------------------------------------------------
// Inbound: task.execute (Cloud Agent → Device)
// ---------------------------------------------------------------------------

/// Parsed content of a `task.execute` message.
/// `task_id` is optional — if absent, the device should generate one.
pub const TaskExecuteContent = struct {
    task_id: ?[]u8, // owned, optional UUID
    prompt: []u8, // owned, required natural-language description

    pub fn deinit(self: *TaskExecuteContent, allocator: std.mem.Allocator) void {
        if (self.task_id) |tid| allocator.free(tid);
        allocator.free(self.prompt);
    }
};

/// Parse the `content` sub-object of a `task.execute` envelope.
/// Input: the inner content JSON `{"taskId":"...","prompt":"..."}`.
/// Returns owned `TaskExecuteContent`; caller must call `.deinit()`.
pub fn parseTaskExecuteContent(allocator: std.mem.Allocator, json: []const u8) !TaskExecuteContent {
    const Repr = struct {
        taskId: ?[]const u8 = null,
        prompt: []const u8,
    };
    const parsed = try std.json.parseFromSlice(Repr, allocator, json, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    const v = parsed.value;

    const prompt = try allocator.dupe(u8, v.prompt);
    errdefer allocator.free(prompt);

    const task_id: ?[]u8 = if (v.taskId) |tid|
        try allocator.dupe(u8, tid)
    else
        null;

    return TaskExecuteContent{
        .task_id = task_id,
        .prompt = prompt,
    };
}

// ---------------------------------------------------------------------------
// Inbound: context.assign (Cloud Agent → Device)
// ---------------------------------------------------------------------------

/// Parsed content of a `context.assign` message.
/// Delivers LLM credentials and optional system prompt to the device.
pub const ContextAssignContent = struct {
    api_key: []u8, // owned — agent.apiKey
    base_url: []u8, // owned — agent.baseUrl
    provider: []u8, // owned — agent.provider
    model: []u8, // owned — agent.model
    soul: ?[]u8, // owned, optional system prompt
    expires_at_ms: i64, // milliseconds since epoch (from expires_at ISO8601)

    pub fn deinit(self: *ContextAssignContent, allocator: std.mem.Allocator) void {
        allocator.free(self.api_key);
        allocator.free(self.base_url);
        allocator.free(self.provider);
        allocator.free(self.model);
        if (self.soul) |s| allocator.free(s);
    }
};

/// Parse the `content` sub-object of a `context.assign` envelope.
/// Input: full content_json of the context.assign message.
/// Returns owned `ContextAssignContent`; caller must call `.deinit()`.
pub fn parseContextAssignContent(allocator: std.mem.Allocator, content_json: []const u8) !ContextAssignContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;

    // Support both top-level fields (legacy) and nested agent object (current).
    const agent_obj: ?std.json.ObjectMap = if (obj.get("agent")) |a|
        switch (a) {
            .object => |o| o,
            else => null,
        }
    else
        null;

    const getField = struct {
        fn get(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
            const v = map.get(key) orelse return null;
            return switch (v) {
                .string => |s| s,
                else => null,
            };
        }
    }.get;

    // Try agent sub-object first, then fall back to top-level.
    const api_key_raw = if (agent_obj) |ao| getField(ao, "apiKey") orelse getField(obj, "apiKey") else getField(obj, "apiKey");
    const base_url_raw = if (agent_obj) |ao| getField(ao, "baseUrl") orelse getField(obj, "baseUrl") else getField(obj, "baseUrl");
    const provider_raw = if (agent_obj) |ao| getField(ao, "provider") orelse getField(obj, "provider") else getField(obj, "provider");
    const model_raw = if (agent_obj) |ao| getField(ao, "model") orelse getField(obj, "model") else getField(obj, "model");

    const api_key = try allocator.dupe(u8, api_key_raw orelse return error.MissingApiKey);
    errdefer allocator.free(api_key);
    const base_url = try allocator.dupe(u8, base_url_raw orelse "https://api.anthropic.com");
    errdefer allocator.free(base_url);
    const provider = try allocator.dupe(u8, provider_raw orelse return error.MissingProvider);
    errdefer allocator.free(provider);
    const model = try allocator.dupe(u8, model_raw orelse return error.MissingModel);
    errdefer allocator.free(model);

    const soul: ?[]u8 = if (obj.get("soul")) |sv| switch (sv) {
        .string => |s| try allocator.dupe(u8, s),
        else => null,
    } else null;
    errdefer if (soul) |s| allocator.free(s);

    // expires_at: accept either integer (unix ms) or ISO8601 string.
    const expires_at_ms: i64 = blk: {
        const ev = obj.get("expires_at") orelse break :blk 0;
        switch (ev) {
            .integer => |i| break :blk i,
            .string => |s| {
                // Parse ISO8601 — for now store as 0 if unparseable.
                _ = s;
                break :blk 0;
            },
            else => break :blk 0,
        }
    };

    return ContextAssignContent{
        .api_key = api_key,
        .base_url = base_url,
        .provider = provider,
        .model = model,
        .soul = soul,
        .expires_at_ms = expires_at_ms,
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

    try w.print("{{\"msgtype\":\"task.result\",\"content\":{{\"task_id\":{},\"status\":{}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(status_str, .{}),
    });
    if (content.message) |msg| {
        try w.print(",\"message\":{}", .{std.json.fmt(msg, .{})});
    }
    if (content.err) |e| {
        try w.print(",\"error\":{}", .{std.json.fmt(e, .{})});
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
            "{{\"msgtype\":\"context.request\",\"content\":{{\"reason\":{}}}}}",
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

    try w.print("{{\"msgtype\":\"task.progress\",\"content\":{{\"task_id\":{},\"status\":{},\"progress\":{{\"percent\":{d}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(content.status, .{}),
        content.percent,
    });
    if (content.message) |msg| {
        try w.print(",\"message\":{}", .{std.json.fmt(msg, .{})});
    }
    try w.writeAll("}}}}");

    return buf.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// A2D envelope parsing — top-level dispatcher
// ---------------------------------------------------------------------------

pub const A2DMsgtype = enum {
    task_execute,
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
        return std.json.stringifyAlloc(allocator, content_val, .{});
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
        \\{"msgtype":"context.assign","content":{"agent":{"apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"anthropic","model":"claude-3"},"soul":"Be helpful.","expires_at":9999999999}}
    ;
    // Extract inner content first.
    const inner = try extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    var c = try parseContextAssignContent(std.testing.allocator, inner);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("sk-test", c.api_key);
    try std.testing.expectEqualStrings("anthropic", c.provider);
    try std.testing.expectEqualStrings("claude-3", c.model);
    try std.testing.expectEqualStrings("Be helpful.", c.soul.?);
    try std.testing.expectEqual(@as(i64, 9999999999), c.expires_at_ms);
}
