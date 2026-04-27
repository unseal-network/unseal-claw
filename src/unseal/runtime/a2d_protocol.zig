//! Runtime-local A2D inbound parser surface.
//!
//! This mirrors the shared A2D contract used by `src/unseal/protocol/a2d.zig`,
//! but lives under `src/unseal/runtime/**` so `zig test src/unseal/runtime/root.zig`
//! can compile without reaching outside the runtime module path.

const std = @import("std");

fn mapCloudProviderId(provider_id: []const u8) []const u8 {
    if (std.mem.eql(u8, provider_id, "google")) return "gemini";
    if (std.mem.eql(u8, provider_id, "kimi-coding")) return "kimi-code";
    return provider_id;
}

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

fn parseOptionalBoolField(obj: std.json.ObjectMap, key: []const u8) !?bool {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .bool => |b| b,
        else => return error.InvalidBoolField,
    };
}

fn hashJsonId(allocator: std.mem.Allocator, json: []const u8) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(json, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
}

fn parseOptionalI64Field(obj: std.json.ObjectMap, key: []const u8) !?i64 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .integer => |integer| integer,
        .float => return error.InvalidA2DEnvelope,
        .string => |string| std.fmt.parseInt(i64, string, 10) catch return error.InvalidA2DEnvelope,
        else => return error.InvalidA2DEnvelope,
    };
}

fn parseOptionalU32Field(obj: std.json.ObjectMap, key: []const u8) !?u32 {
    const value = obj.get(key) orelse return null;
    const parsed: i64 = switch (value) {
        .integer => |integer| integer,
        .float => return error.InvalidA2DEnvelope,
        .string => |string| std.fmt.parseInt(i64, string, 10) catch return error.InvalidA2DEnvelope,
        else => return error.InvalidA2DEnvelope,
    };
    if (parsed < 0) return error.InvalidA2DEnvelope;
    return @intCast(parsed);
}

fn validateEmbeddedJson(allocator: std.mem.Allocator, json: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
}

fn writeEmbeddedJsonField(
    writer: anytype,
    allocator: std.mem.Allocator,
    field_name: []const u8,
    json: []const u8,
) !void {
    try validateEmbeddedJson(allocator, json);
    try writer.print(",\"{s}\":", .{field_name});
    try writer.writeAll(json);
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

pub const TaskExecuteContent = struct {
    task_id: ?[]u8,
    prompt: []u8,
    delegation: ?TaskExecuteDelegation,
    room_context: ?TaskExecuteRoomContext,
    d2d_payload: ?D2DPayload,

    pub fn deinit(self: *TaskExecuteContent, allocator: std.mem.Allocator) void {
        if (self.task_id) |tid| allocator.free(tid);
        allocator.free(self.prompt);
        if (self.delegation) |*value| value.deinit(allocator);
        if (self.room_context) |*value| value.deinit(allocator);
        if (self.d2d_payload) |*payload| payload.deinit(allocator);
    }
};

pub const TaskExecuteDelegation = struct {
    mode: []u8,
    max_subagents: ?u32,
    budget_time_ms: ?i64,

    pub fn deinit(self: *const TaskExecuteDelegation, allocator: std.mem.Allocator) void {
        allocator.free(self.mode);
    }
};

pub const TaskExecuteRoomContext = struct {
    room_id: []u8,
    thread_id: ?[]u8,

    pub fn deinit(self: *const TaskExecuteRoomContext, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        if (self.thread_id) |value| allocator.free(value);
    }
};

fn isValidDelegationMode(mode: []const u8) bool {
    return std.mem.eql(u8, mode, "local_only") or
        std.mem.eql(u8, mode, "allow_local_subagents") or
        std.mem.eql(u8, mode, "prefer_local_subagents") or
        std.mem.eql(u8, mode, "require_local_subagents");
}

fn parseTaskExecuteDelegationValue(
    allocator: std.mem.Allocator,
    value: std.json.Value,
) !TaskExecuteDelegation {
    const obj = switch (value) {
        .object => |map| map,
        else => return error.InvalidTaskExecuteDelegation,
    };

    const mode_raw = getStringField(obj, "mode") orelse return error.MissingTaskExecuteDelegationMode;
    if (!isValidDelegationMode(mode_raw)) return error.InvalidTaskExecuteDelegationMode;

    const mode = try allocator.dupe(u8, mode_raw);
    errdefer allocator.free(mode);

    return .{
        .mode = mode,
        .max_subagents = try parseOptionalU32Field(obj, "max_subagents"),
        .budget_time_ms = try parseOptionalI64Field(obj, "budget_time_ms"),
    };
}

fn parseTaskExecuteRoomContextValue(
    allocator: std.mem.Allocator,
    room_context_value: std.json.Value,
) !TaskExecuteRoomContext {
    const obj = switch (room_context_value) {
        .object => |map| map,
        else => return error.InvalidTaskExecuteRoomContext,
    };

    const room_id_raw = getStringField(obj, "room_id") orelse getStringField(obj, "roomId") orelse return error.MissingTaskExecuteRoomId;
    const room_id = try allocator.dupe(u8, room_id_raw);
    errdefer allocator.free(room_id);
    const thread_id = try dupeOptionalString(allocator, getStringField(obj, "thread_id") orelse getStringField(obj, "threadId"));
    errdefer if (thread_id) |thread_id_value| allocator.free(thread_id_value);

    return .{
        .room_id = room_id,
        .thread_id = thread_id,
    };
}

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

    const delegation: ?TaskExecuteDelegation = if (obj.get("delegation")) |delegation_value|
        try parseTaskExecuteDelegationValue(allocator, delegation_value)
    else
        null;
    errdefer if (delegation) |*value| value.deinit(allocator);

    const room_context: ?TaskExecuteRoomContext = if (obj.get("room_context")) |room_context_value|
        try parseTaskExecuteRoomContextValue(allocator, room_context_value)
    else
        null;
    errdefer if (room_context) |*value| value.deinit(allocator);

    const d2d_payload: ?D2DPayload = if (obj.get("d2d_payload")) |payload_value|
        try parseD2DPayloadValue(allocator, payload_value)
    else
        null;
    errdefer if (d2d_payload) |*payload| payload.deinit(allocator);

    return .{
        .task_id = task_id,
        .prompt = prompt,
        .delegation = delegation,
        .room_context = room_context,
        .d2d_payload = d2d_payload,
    };
}

// ---------------------------------------------------------------------------
// Outbound: context.request (Device → Cloud Agent)
// ---------------------------------------------------------------------------

pub const ContextRequestContent = struct {
    meta: MessageMetaView,
    reason: ?[]const u8 = null,
    known_lease_id: ?[]const u8 = null,
    want_memory_sync: ?bool = null,
    want_skill_index: ?bool = null,
};

fn normalizeContextRequestReason(reason: ?[]const u8) ?[]const u8 {
    const value = reason orelse return null;
    if (value.len == 0) return null;
    if (std.mem.eql(u8, value, "startup") or
        std.mem.eql(u8, value, "initial") or
        std.mem.eql(u8, value, "refresh") or
        std.mem.eql(u8, value, "recovery") or
        std.mem.eql(u8, value, "expired") or
        std.mem.eql(u8, value, "invalidated"))
    {
        return value;
    }
    if (std.mem.indexOf(u8, value, "startup") != null) return "startup";
    if (std.mem.indexOf(u8, value, "refresh") != null) return "refresh";
    if (std.mem.indexOf(u8, value, "recovery") != null) return "recovery";
    if (std.mem.indexOf(u8, value, "expired") != null) return "expired";
    if (std.mem.indexOf(u8, value, "invalid") != null) return "invalidated";
    return "initial";
}

pub fn serializeContextRequest(allocator: std.mem.Allocator, content: ContextRequestContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "context.request", content.meta);
    try writer.writeAll(",\"content\":{");

    var wrote_field = false;
    if (normalizeContextRequestReason(content.reason)) |value| {
        try writer.print("\"reason\":{f}", .{std.json.fmt(value, .{})});
        wrote_field = true;
    }
    if (content.known_lease_id) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"known_lease_id\":{f}", .{std.json.fmt(value, .{})});
        wrote_field = true;
    }
    if (content.want_memory_sync) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"want_memory_sync\":{}", .{value});
        wrote_field = true;
    }
    if (content.want_skill_index) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"want_skill_index\":{}", .{value});
    }

    try writer.writeAll("}}");
    return writer_buf.toOwnedSlice();
}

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
    }
};

pub const StsPayload = struct {
    credentials: StsCredentials,
    s3_config: S3Config,

    pub fn deinit(self: *StsPayload, allocator: std.mem.Allocator) void {
        self.credentials.deinit(allocator);
        self.s3_config.deinit(allocator);
    }
};

pub const ContextAssignContent = struct {
    agent_id: []u8,
    api_key: ?[]u8,
    base_url: ?[]u8,
    provider: []u8,
    model: []u8,
    soul: ?[]u8,
    sts: ?StsPayload,
    expires_at_ms: i64,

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

fn parseIso8601ToMs(s: []const u8) !i64 {
    if (s.len < 20) return error.InvalidIso8601;
    if (s[4] != '-' or
        s[7] != '-' or
        s[10] != 'T' or
        s[13] != ':' or
        s[16] != ':')
    {
        return error.InvalidIso8601;
    }

    var fraction_ms: i64 = 0;
    var tz_index: usize = 19;
    if (s[19] == '.') {
        tz_index = 20;
        while (tz_index < s.len and s[tz_index] >= '0' and s[tz_index] <= '9') : (tz_index += 1) {}
        const frac = s[20..tz_index];
        if (frac.len == 0) return error.InvalidIso8601;

        var padded: [3]u8 = .{ '0', '0', '0' };
        const keep = @min(frac.len, padded.len);
        for (frac[0..keep], 0..) |ch, idx| {
            if (ch < '0' or ch > '9') return error.InvalidIso8601;
            padded[idx] = ch;
        }
        for (frac[keep..]) |ch| {
            if (ch < '0' or ch > '9') return error.InvalidIso8601;
        }
        fraction_ms = std.fmt.parseInt(i64, padded[0..], 10) catch return error.InvalidIso8601;
    }

    const year = std.fmt.parseInt(i32, s[0..4], 10) catch return error.InvalidIso8601;
    const month = std.fmt.parseInt(u8, s[5..7], 10) catch return error.InvalidIso8601;
    const day = std.fmt.parseInt(u8, s[8..10], 10) catch return error.InvalidIso8601;
    const hour = std.fmt.parseInt(u8, s[11..13], 10) catch return error.InvalidIso8601;
    const minute = std.fmt.parseInt(u8, s[14..16], 10) catch return error.InvalidIso8601;
    const second = std.fmt.parseInt(u8, s[17..19], 10) catch return error.InvalidIso8601;

    if (month < 1 or month > 12) return error.InvalidIso8601;
    if (hour > 23) return error.InvalidIso8601;
    if (minute > 59) return error.InvalidIso8601;
    if (second > 59) return error.InvalidIso8601;

    const max_day: u8 = switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (std.time.epoch.isLeapYear(@intCast(year))) 29 else 28,
        else => unreachable,
    };
    if (day < 1 or day > max_day) return error.InvalidIso8601;

    const y: i64 = if (month <= 2) year - 1 else year;
    const era: i64 = @divFloor(y, 400);
    const yoe: i64 = y - era * 400;
    const m: i64 = month;
    const doy: i64 = @divFloor((153 * (if (m > 2) m - 3 else m + 9) + 2), 5) + day - 1;
    const doe: i64 = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days: i64 = era * 146097 + doe - 719468;
    const local_s: i64 = days * 86400 + @as(i64, hour) * 3600 + @as(i64, minute) * 60 + @as(i64, second);

    const tz = s[tz_index..];
    const offset_seconds: i64 = blk: {
        if (tz.len == 1 and tz[0] == 'Z') break :blk 0;
        if (tz.len != 6 and tz.len != 5) return error.InvalidIso8601;
        const sign: i64 = switch (tz[0]) {
            '+' => 1,
            '-' => -1,
            else => return error.InvalidIso8601,
        };

        const hours = std.fmt.parseInt(i64, tz[1..3], 10) catch return error.InvalidIso8601;
        if (hours > 23) return error.InvalidIso8601;

        const minutes = if (tz.len == 6) blk_minutes: {
            if (tz[3] != ':') return error.InvalidIso8601;
            break :blk_minutes std.fmt.parseInt(i64, tz[4..6], 10) catch return error.InvalidIso8601;
        } else blk_minutes: {
            break :blk_minutes std.fmt.parseInt(i64, tz[3..5], 10) catch return error.InvalidIso8601;
        };
        if (minutes > 59) return error.InvalidIso8601;

        break :blk sign * (hours * 3600 + minutes * 60);
    };

    const unix_s: i64 = local_s - offset_seconds;
    return unix_s * 1000 + fraction_ms;
}

fn parseStsPayload(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !?StsPayload {
    const sts_val = obj.get("sts") orelse return null;
    const sts_obj = switch (sts_val) {
        .object => |value| value,
        else => return error.InvalidStsPayload,
    };

    const creds_val = sts_obj.get("credentials") orelse return error.InvalidStsPayload;
    const creds_obj = switch (creds_val) {
        .object => |value| value,
        else => return error.InvalidStsPayload,
    };

    const s3_val = sts_obj.get("s3Config") orelse return error.InvalidStsPayload;
    const s3_obj = switch (s3_val) {
        .object => |value| value,
        else => return error.InvalidStsPayload,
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

    return .{
        .credentials = .{
            .access_key_id = access_key_id,
            .secret_access_key = secret_access_key,
            .session_token = session_token,
            .expiration = expiration,
        },
        .s3_config = .{
            .endpoint = endpoint,
            .region = region,
            .bucket = bucket,
            .prefix = prefix,
        },
    };
}

pub fn parseContextAssignContent(allocator: std.mem.Allocator, content_json: []const u8) !ContextAssignContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidContextAssignContent,
    };

    const agent_obj: ?std.json.ObjectMap = if (obj.get("agent")) |a|
        switch (a) {
            .object => |o| o,
            else => return error.InvalidAgentShape,
        }
    else
        null;

    const agent_id_raw = if (agent_obj) |ao| getStringField(ao, "id") orelse getStringField(obj, "agentId") else getStringField(obj, "agentId");
    const agent_id = try allocator.dupe(u8, agent_id_raw orelse return error.MissingAgentId);
    errdefer allocator.free(agent_id);

    const api_key_raw = if (agent_obj) |ao| getStringField(ao, "apiKey") orelse getStringField(obj, "apiKey") else getStringField(obj, "apiKey");
    const base_url_raw = if (agent_obj) |ao| getStringField(ao, "baseUrl") orelse getStringField(obj, "baseUrl") else getStringField(obj, "baseUrl");
    const provider_raw = if (agent_obj) |ao| getStringField(ao, "provider") orelse getStringField(obj, "provider") else getStringField(obj, "provider");
    const model_raw = if (agent_obj) |ao| getStringField(ao, "model") orelse getStringField(obj, "model") else getStringField(obj, "model");

    const api_key = try dupeOptionalString(allocator, api_key_raw);
    errdefer if (api_key) |s| allocator.free(s);
    const base_url = try dupeOptionalString(allocator, base_url_raw);
    errdefer if (base_url) |s| allocator.free(s);
    const provider = try allocator.dupe(u8, mapCloudProviderId(provider_raw orelse return error.MissingProvider));
    errdefer allocator.free(provider);
    const model = try allocator.dupe(u8, model_raw orelse return error.MissingModel);
    errdefer allocator.free(model);

    const soul: ?[]u8 = if (obj.get("soul")) |sv| switch (sv) {
        .string => |s| try allocator.dupe(u8, s),
        .null => null,
        else => return error.InvalidSoulShape,
    } else null;
    errdefer if (soul) |s| allocator.free(s);

    var sts = try parseStsPayload(allocator, obj);
    errdefer if (sts) |*s| {
        s.deinit(allocator);
    };

    const expires_at_ms: i64 = blk: {
        const expires_at = obj.get("expires_at") orelse break :blk 0;
        switch (expires_at) {
            .integer => |value| break :blk value,
            .string => |value| break :blk try parseIso8601ToMs(value),
            else => return error.InvalidIso8601,
        }
    };

    return .{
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

pub const TaskCancelContent = struct {
    task_id: []u8,
    reason: ?[]u8,

    pub fn deinit(self: *TaskCancelContent, allocator: std.mem.Allocator) void {
        allocator.free(self.task_id);
        if (self.reason) |value| allocator.free(value);
    }
};

pub fn parseTaskCancelContent(allocator: std.mem.Allocator, json: []const u8) !TaskCancelContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidTaskCancelContent,
    };

    const task_id_raw = getStringField(obj, "task_id") orelse getStringField(obj, "taskId") orelse return error.MissingTaskId;
    const task_id = try allocator.dupe(u8, task_id_raw);
    errdefer allocator.free(task_id);
    const reason = try dupeOptionalString(allocator, getStringField(obj, "reason"));
    errdefer if (reason) |value| allocator.free(value);

    return .{
        .task_id = task_id,
        .reason = reason,
    };
}

pub const ToolCancelContent = struct {
    call_id: []u8,
    reason: ?[]u8,

    pub fn deinit(self: *ToolCancelContent, allocator: std.mem.Allocator) void {
        allocator.free(self.call_id);
        if (self.reason) |value| allocator.free(value);
    }
};

pub fn parseToolCancelContent(allocator: std.mem.Allocator, json: []const u8) !ToolCancelContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidToolCancelContent,
    };

    const call_id_raw = getStringField(obj, "call_id") orelse getStringField(obj, "callId") orelse return error.MissingCallId;
    const call_id = try allocator.dupe(u8, call_id_raw);
    errdefer allocator.free(call_id);
    const reason = try dupeOptionalString(allocator, getStringField(obj, "reason"));
    errdefer if (reason) |value| allocator.free(value);

    return .{
        .call_id = call_id,
        .reason = reason,
    };
}

pub const MessageMeta = struct {
    id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64,
    reply_to: ?[]u8,
    causation_id: ?[]u8,

    pub fn deinit(self: *MessageMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.agent_id);
        if (self.lease_id) |value| allocator.free(value);
        if (self.reply_to) |value| allocator.free(value);
        if (self.causation_id) |value| allocator.free(value);
        self.* = undefined;
    }
};

pub const MessageMetaView = struct {
    id: []const u8,
    agent_id: []const u8,
    lease_id: ?[]const u8 = null,
    reply_to: ?[]const u8 = null,
    causation_id: ?[]const u8 = null,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64 = null,
};

pub const ToolResultStatus = enum {
    completed,
    failed,
    cancelled,
};

fn writeEnvelopePrefix(writer: anytype, msgtype: []const u8, meta: MessageMetaView) !void {
    try writer.print(
        "{{\"v\":1,\"msgtype\":{f},\"id\":{f},\"agent_id\":{f},\"ts\":{d},\"attempt\":{d}",
        .{
            std.json.fmt(msgtype, .{}),
            std.json.fmt(meta.id, .{}),
            std.json.fmt(meta.agent_id, .{}),
            meta.ts,
            meta.attempt,
        },
    );
    if (meta.deadline_ms) |deadline_ms| {
        try writer.print(",\"deadline_ms\":{d}", .{deadline_ms});
    }
    if (meta.reply_to) |reply_to| {
        try writer.print(",\"reply_to\":{f}", .{std.json.fmt(reply_to, .{})});
    }
    if (meta.causation_id) |causation_id| {
        try writer.print(",\"causation_id\":{f}", .{std.json.fmt(causation_id, .{})});
    }
}

pub const TaskAcceptedContent = struct {
    meta: MessageMetaView,
    task_id: []const u8,
};

pub const ToolAcceptedContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
};

pub const ToolProgressContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
    state: []const u8,
    percent: ?u8 = null,
    message: ?[]const u8 = null,
};

pub const ToolOutputKind = enum {
    text,
    json,
};

pub const ToolOutputData = union(ToolOutputKind) {
    text: []const u8,
    json: []const u8,
};

pub const ToolOutputContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
    seq: u32,
    data: ToolOutputData,
};

pub const ToolResultContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
    status: ToolResultStatus,
    output_text: ?[]const u8 = null,
    structured_output: ?[]const u8 = null,
    error_code: ?[]const u8 = null,
    error_message: ?[]const u8 = null,
};

pub const CapabilityKind = enum {
    tool,
    skill,
    device,
};

pub const CapabilityDescriptor = struct {
    name: []const u8,
    kind: CapabilityKind,
    summary: []const u8,
    direct_callable: bool,
    requires_agent: bool,
    invoke_via: ?[]const u8 = null,
    invoke_name: ?[]const u8 = null,
    skill_id: ?[]const u8 = null,
    manifest_version: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
    parameters_json: ?[]const u8 = null,
};

pub const CapabilityListResultContent = struct {
    meta: MessageMetaView,
    capabilities: []const CapabilityDescriptor,
};

pub const CapabilityDescribeResultContent = struct {
    meta: MessageMetaView,
    capability: CapabilityDescriptor,
};

pub const CapabilityDescribeRequestContent = struct {
    name: []u8,

    pub fn deinit(self: *CapabilityDescribeRequestContent, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        self.* = undefined;
    }
};

pub const CapabilityListRequestContent = struct {
    include_tools: bool = true,
    include_skills: bool = false,
    include_device_caps: bool = false,
};

pub const SkillExecutionMode = enum {
    remote_skill,
};

pub const SkillEntryKind = enum {
    file,
    dir,
};

pub const SkillCatalogRequestContent = struct {
    include_optional_entries: bool = false,
};

pub const SkillCatalogSkill = struct {
    skill_id: []const u8,
    summary: []const u8,
    execution_mode: SkillExecutionMode,
    invoke_via: []const u8,
    invoke_name: ?[]const u8 = null,
    guaranteed_entries: []const []const u8,
    optional_entry_roots: []const []const u8,
    manifest_version: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
};

pub const SkillCatalogResultContent = struct {
    meta: MessageMetaView,
    catalog_version: ?[]const u8 = null,
    skills: []const SkillCatalogSkill,
};

pub const SkillEntriesRequestContent = struct {
    skill_id: []u8,
    entry_path: []u8,

    pub fn deinit(self: *SkillEntriesRequestContent, allocator: std.mem.Allocator) void {
        allocator.free(self.skill_id);
        allocator.free(self.entry_path);
    }
};

pub const SkillEntriesResultEntry = struct {
    entry_path: []const u8,
    entry_kind: SkillEntryKind,
};

pub const SkillEntriesResultContent = struct {
    meta: MessageMetaView,
    skill_id: []const u8,
    entry_path: []const u8,
    entries: []const SkillEntriesResultEntry,
    files_manifest_version: ?[]const u8 = null,
};

pub const SkillEntryStatRequestContent = struct {
    skill_id: []u8,
    entry_path: []u8,

    pub fn deinit(self: *SkillEntryStatRequestContent, allocator: std.mem.Allocator) void {
        allocator.free(self.skill_id);
        allocator.free(self.entry_path);
    }
};

pub const SkillEntryStatResultContent = struct {
    meta: MessageMetaView,
    skill_id: []const u8,
    entry_path: []const u8,
    entry_kind: SkillEntryKind,
    content_type: ?[]const u8 = null,
    content_encoding: ?[]const u8 = null,
    size_bytes: ?u64 = null,
    etag: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
};

pub const SkillEntryReadRequestContent = struct {
    skill_id: []u8,
    entry_path: []u8,

    pub fn deinit(self: *SkillEntryReadRequestContent, allocator: std.mem.Allocator) void {
        allocator.free(self.skill_id);
        allocator.free(self.entry_path);
    }
};

pub const SkillEntryReadResultContent = struct {
    meta: MessageMetaView,
    skill_id: []const u8,
    entry_path: []const u8,
    content_type: ?[]const u8 = null,
    content_encoding: ?[]const u8 = null,
    content: []const u8,
    etag: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
};

pub const ContextInvalidateContent = struct {
    lease_id: ?[]u8,
    reason: ?[]u8,

    pub fn deinit(self: *ContextInvalidateContent, allocator: std.mem.Allocator) void {
        if (self.lease_id) |value| allocator.free(value);
        if (self.reason) |value| allocator.free(value);
        self.* = undefined;
    }
};

fn capabilityKindString(kind: CapabilityKind) []const u8 {
    return switch (kind) {
        .tool => "tool",
        .skill => "skill",
        .device => "device",
    };
}

fn writeCapabilityDescriptor(
    writer: anytype,
    allocator: std.mem.Allocator,
    descriptor: CapabilityDescriptor,
) !void {
    try writer.print(
        "{{\"name\":{f},\"kind\":{f},\"summary\":{f},\"direct_callable\":{},\"requires_agent\":{}",
        .{
            std.json.fmt(descriptor.name, .{}),
            std.json.fmt(capabilityKindString(descriptor.kind), .{}),
            std.json.fmt(descriptor.summary, .{}),
            descriptor.direct_callable,
            descriptor.requires_agent,
        },
    );
    try writeEmbeddedJsonField(writer, allocator, "parameters_json", descriptor.parameters_json orelse "{}");
    if (descriptor.invoke_via) |invoke_via| {
        try writer.print(",\"invoke_via\":{f}", .{std.json.fmt(invoke_via, .{})});
    }
    if (descriptor.invoke_name) |invoke_name| {
        try writer.print(",\"invoke_name\":{f}", .{std.json.fmt(invoke_name, .{})});
    }
    if (descriptor.skill_id) |skill_id| {
        try writer.print(",\"skill_id\":{f}", .{std.json.fmt(skill_id, .{})});
    }
    if (descriptor.manifest_version) |manifest_version| {
        try writer.print(",\"manifest_version\":{f}", .{std.json.fmt(manifest_version, .{})});
    }
    if (descriptor.files_manifest_version) |files_manifest_version| {
        try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
    }
    try writer.writeAll("}");
}

pub fn serializeToolResult(allocator: std.mem.Allocator, content: ToolResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    const status_str: []const u8 = switch (content.status) {
        .completed => "completed",
        .failed => "failed",
        .cancelled => "cancelled",
    };

    try writeEnvelopePrefix(writer, "tool.result", content.meta);
    try writer.print(",\"content\":{{\"call_id\":{f},\"status\":{f}", .{
        std.json.fmt(content.call_id, .{}),
        std.json.fmt(status_str, .{}),
    });
    if (content.output_text) |output_text| {
        try writer.print(",\"output_text\":{f}", .{std.json.fmt(output_text, .{})});
    }
    if (content.structured_output) |structured_output| {
        try writeEmbeddedJsonField(writer, allocator, "structured_output", structured_output);
    }
    if (content.error_code) |error_code| {
        try writer.print(",\"error_code\":{f}", .{std.json.fmt(error_code, .{})});
    }
    if (content.error_message) |error_message| {
        try writer.print(",\"error_message\":{f}", .{std.json.fmt(error_message, .{})});
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn serializeToolProgress(allocator: std.mem.Allocator, content: ToolProgressContent) ![]u8 {
    if (content.state.len == 0) return error.InvalidToolProgressState;
    if (content.percent) |percent| {
        if (percent > MAX_TASK_PROGRESS_PERCENT) return error.InvalidToolProgressPercent;
    }

    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "tool.progress", content.meta);
    try writer.print(",\"content\":{{\"call_id\":{f},\"state\":{f}", .{
        std.json.fmt(content.call_id, .{}),
        std.json.fmt(content.state, .{}),
    });
    if (content.percent) |percent| {
        try writer.print(",\"percent\":{d}", .{percent});
    }
    if (content.message) |message| {
        try writer.print(",\"message\":{f}", .{std.json.fmt(message, .{})});
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn serializeToolOutput(allocator: std.mem.Allocator, content: ToolOutputContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "tool.output", content.meta);
    try writer.print(",\"content\":{{\"call_id\":{f},\"seq\":{d}", .{
        std.json.fmt(content.call_id, .{}),
        content.seq,
    });
    switch (content.data) {
        .text => |text| {
            try writer.writeAll(",\"kind\":\"text\"");
            try writer.print(",\"data\":{f}", .{std.json.fmt(text, .{})});
        },
        .json => |json| {
            try writer.writeAll(",\"kind\":\"json\"");
            try writeEmbeddedJsonField(writer, allocator, "data", json);
        },
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn serializeCapabilityListResult(allocator: std.mem.Allocator, content: CapabilityListResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "capability.list.result", content.meta);
    try writer.writeAll(",\"content\":{\"capabilities\":[");
    for (content.capabilities, 0..) |descriptor, index| {
        if (index != 0) try writer.writeAll(",");
        try writeCapabilityDescriptor(writer, allocator, descriptor);
    }
    try writer.writeAll("]}}");
    return writer_buf.toOwnedSlice();
}

pub fn serializeCapabilityDescribeResult(allocator: std.mem.Allocator, content: CapabilityDescribeResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "capability.describe.result", content.meta);
    try writer.writeAll(",\"content\":");
    try writeCapabilityDescriptor(writer, allocator, content.capability);
    try writer.writeAll("}");
    return writer_buf.toOwnedSlice();
}

pub const ErrorContent = struct {
    meta: MessageMetaView,
    code: []const u8,
    message: []const u8,
    retryable: bool,
    related_id: ?[]const u8 = null,
    details: ?[]const u8 = null,
};

pub fn serializeTaskAccepted(allocator: std.mem.Allocator, content: TaskAcceptedContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "task.accepted", content.meta);
    try writer.writeAll(",\"content\":{\"task_id\":");
    try writer.print("{f}", .{std.json.fmt(content.task_id, .{})});
    try writer.writeAll(",\"state\":\"accepted\"");
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn serializeToolAccepted(allocator: std.mem.Allocator, content: ToolAcceptedContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "tool.accepted", content.meta);
    try writer.writeAll(",\"content\":{\"call_id\":");
    try writer.print("{f}", .{std.json.fmt(content.call_id, .{})});
    try writer.writeAll(",\"state\":\"accepted\"");
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn serializeError(allocator: std.mem.Allocator, content: ErrorContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "error", content.meta);
    try writer.writeAll(",\"content\":{\"code\":");
    try writer.print("{f}", .{std.json.fmt(content.code, .{})});
    try writer.writeAll(",\"message\":");
    try writer.print("{f}", .{std.json.fmt(content.message, .{})});
    try writer.print(",\"retryable\":{}", .{content.retryable});
    if (content.related_id) |related_id| {
        try writer.print(",\"related_id\":{f}", .{std.json.fmt(related_id, .{})});
    }
    if (content.details) |details| {
        try writeEmbeddedJsonField(writer, allocator, "details", details);
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub fn parseCapabilityDescribeContent(allocator: std.mem.Allocator, json: []const u8) !CapabilityDescribeRequestContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidCapabilityDescribeContent,
    };
    const name_raw = getStringField(obj, "name") orelse return error.MissingCapabilityName;
    return .{ .name = try allocator.dupe(u8, name_raw) };
}

pub fn parseCapabilityListContent(allocator: std.mem.Allocator, json: []const u8) !CapabilityListRequestContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidCapabilityListContent,
    };
    return .{
        .include_tools = (try parseOptionalBoolField(obj, "include_tools")) orelse true,
        .include_skills = (try parseOptionalBoolField(obj, "include_skills")) orelse false,
        .include_device_caps = (try parseOptionalBoolField(obj, "include_device_caps")) orelse false,
    };
}

fn skillExecutionModeString(mode: SkillExecutionMode) []const u8 {
    return switch (mode) {
        .remote_skill => "remote_skill",
    };
}

fn skillEntryKindString(kind: SkillEntryKind) []const u8 {
    return switch (kind) {
        .file => "file",
        .dir => "dir",
    };
}

fn writeStringArrayField(writer: anytype, field_name: []const u8, values: []const []const u8) !void {
    try writer.print(",\"{s}\":[", .{field_name});
    for (values, 0..) |value, index| {
        if (index != 0) try writer.writeAll(",");
        try writer.print("{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("]");
}

fn writeSkillCatalogSkill(writer: anytype, skill: SkillCatalogSkill) !void {
    try writer.print(
        "{{\"skill_id\":{f},\"summary\":{f},\"execution_mode\":{f},\"invoke_via\":{f}",
        .{
            std.json.fmt(skill.skill_id, .{}),
            std.json.fmt(skill.summary, .{}),
            std.json.fmt(skillExecutionModeString(skill.execution_mode), .{}),
            std.json.fmt(skill.invoke_via, .{}),
        },
    );
    if (skill.invoke_name) |invoke_name| {
        try writer.print(",\"invoke_name\":{f}", .{std.json.fmt(invoke_name, .{})});
    }
    try writeStringArrayField(writer, "guaranteed_entries", skill.guaranteed_entries);
    try writeStringArrayField(writer, "optional_entry_roots", skill.optional_entry_roots);
    if (skill.manifest_version) |manifest_version| {
        try writer.print(",\"manifest_version\":{f}", .{std.json.fmt(manifest_version, .{})});
    }
    if (skill.files_manifest_version) |files_manifest_version| {
        try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
    }
    try writer.writeAll("}");
}

pub fn serializeSkillCatalogResult(allocator: std.mem.Allocator, content: SkillCatalogResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "skill.catalog.result", content.meta);
    try writer.writeAll(",\"content\":{");
    var wrote_field = false;
    if (content.catalog_version) |catalog_version| {
        try writer.print("\"catalog_version\":{f}", .{std.json.fmt(catalog_version, .{})});
        wrote_field = true;
    }
    if (wrote_field) try writer.writeAll(",");
    try writer.writeAll("\"skills\":[");
    for (content.skills, 0..) |skill, index| {
        if (index != 0) try writer.writeAll(",");
        try writeSkillCatalogSkill(writer, skill);
    }
    try writer.writeAll("]}}");
    return writer_buf.toOwnedSlice();
}

pub fn parseSkillCatalogContent(allocator: std.mem.Allocator, json: []const u8) !SkillCatalogRequestContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidSkillCatalogContent,
    };
    return .{
        .include_optional_entries = (try parseOptionalBoolField(obj, "include_optional_entries")) orelse false,
    };
}

pub fn parseSkillEntriesContent(allocator: std.mem.Allocator, json: []const u8) !SkillEntriesRequestContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidSkillEntriesContent,
    };

    const skill_id = try allocator.dupe(u8, getStringField(obj, "skill_id") orelse getStringField(obj, "skillId") orelse return error.MissingSkillId);
    errdefer allocator.free(skill_id);
    const entry_path = try allocator.dupe(u8, getStringField(obj, "entry_path") orelse getStringField(obj, "entryPath") orelse "");
    errdefer allocator.free(entry_path);
    return .{
        .skill_id = skill_id,
        .entry_path = entry_path,
    };
}

pub fn serializeSkillEntriesResult(allocator: std.mem.Allocator, content: SkillEntriesResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "skill.entries.result", content.meta);
    try writer.print(",\"content\":{{\"skill_id\":{f},\"entry_path\":{f},\"entries\":[", .{
        std.json.fmt(content.skill_id, .{}),
        std.json.fmt(content.entry_path, .{}),
    });
    for (content.entries, 0..) |entry, index| {
        if (index != 0) try writer.writeAll(",");
        try writer.print("{{\"entry_path\":{f},\"entry_kind\":{f}}}", .{
            std.json.fmt(entry.entry_path, .{}),
            std.json.fmt(skillEntryKindString(entry.entry_kind), .{}),
        });
    }
    try writer.writeAll("]");
    if (content.files_manifest_version) |files_manifest_version| {
        try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
    }
    try writer.writeAll("}}");
    return writer_buf.toOwnedSlice();
}

pub fn parseSkillEntryStatContent(allocator: std.mem.Allocator, json: []const u8) !SkillEntryStatRequestContent {
    const parsed = try parseSkillEntriesContent(allocator, json);
    return .{
        .skill_id = parsed.skill_id,
        .entry_path = parsed.entry_path,
    };
}

pub fn serializeSkillEntryStatResult(allocator: std.mem.Allocator, content: SkillEntryStatResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "skill.entry.stat.result", content.meta);
    try writer.print(",\"content\":{{\"skill_id\":{f},\"entry_path\":{f},\"entry_kind\":{f}", .{
        std.json.fmt(content.skill_id, .{}),
        std.json.fmt(content.entry_path, .{}),
        std.json.fmt(skillEntryKindString(content.entry_kind), .{}),
    });
    if (content.content_type) |content_type| {
        try writer.print(",\"content_type\":{f}", .{std.json.fmt(content_type, .{})});
    }
    if (content.content_encoding) |content_encoding| {
        try writer.print(",\"content_encoding\":{f}", .{std.json.fmt(content_encoding, .{})});
    }
    if (content.size_bytes) |size_bytes| {
        try writer.print(",\"size_bytes\":{d}", .{size_bytes});
    }
    if (content.etag) |etag| {
        try writer.print(",\"etag\":{f}", .{std.json.fmt(etag, .{})});
    }
    if (content.files_manifest_version) |files_manifest_version| {
        try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
    }
    try writer.writeAll("}}");
    return writer_buf.toOwnedSlice();
}

pub fn parseSkillEntryReadContent(allocator: std.mem.Allocator, json: []const u8) !SkillEntryReadRequestContent {
    const parsed = try parseSkillEntriesContent(allocator, json);
    return .{
        .skill_id = parsed.skill_id,
        .entry_path = parsed.entry_path,
    };
}

pub fn serializeSkillEntryReadResult(allocator: std.mem.Allocator, content: SkillEntryReadResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "skill.entry.read.result", content.meta);
    try writer.print(",\"content\":{{\"skill_id\":{f},\"entry_path\":{f}", .{
        std.json.fmt(content.skill_id, .{}),
        std.json.fmt(content.entry_path, .{}),
    });
    if (content.content_type) |content_type| {
        try writer.print(",\"content_type\":{f}", .{std.json.fmt(content_type, .{})});
    }
    if (content.content_encoding) |content_encoding| {
        try writer.print(",\"content_encoding\":{f}", .{std.json.fmt(content_encoding, .{})});
    }
    try writer.print(",\"content\":{f}", .{std.json.fmt(content.content, .{})});
    if (content.etag) |etag| {
        try writer.print(",\"etag\":{f}", .{std.json.fmt(etag, .{})});
    }
    if (content.files_manifest_version) |files_manifest_version| {
        try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
    }
    try writer.writeAll("}}");
    return writer_buf.toOwnedSlice();
}

pub fn parseContextInvalidateContent(allocator: std.mem.Allocator, json: []const u8) !ContextInvalidateContent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidContextInvalidateContent,
    };
    return .{
        .lease_id = try dupeOptionalString(allocator, getStringField(obj, "lease_id") orelse getStringField(obj, "leaseId")),
        .reason = try dupeOptionalString(allocator, getStringField(obj, "reason")),
    };
}

// ---------------------------------------------------------------------------
// Outbound: task.result / task.progress (Device → Cloud Agent)
// ---------------------------------------------------------------------------

pub const TaskResultStatus = enum {
    completed,
    failed,
    cancelled,
};

pub const TaskResultContent = struct {
    meta: MessageMetaView,
    task_id: []const u8,
    status: TaskResultStatus,
    output_text: ?[]const u8 = null,
    structured_output: ?[]const u8 = null,
    error_code: ?[]const u8 = null,
    error_message: ?[]const u8 = null,
};

pub fn serializeTaskResult(allocator: std.mem.Allocator, content: TaskResultContent) ![]u8 {
    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    const status_str: []const u8 = switch (content.status) {
        .completed => "completed",
        .failed => "failed",
        .cancelled => "cancelled",
    };

    try writeEnvelopePrefix(writer, "task.result", content.meta);
    try writer.print(",\"content\":{{\"task_id\":{f},\"status\":{f}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(status_str, .{}),
    });
    if (content.output_text) |output_text| {
        try writer.print(",\"output_text\":{f}", .{std.json.fmt(output_text, .{})});
    }
    if (content.structured_output) |structured_output| {
        try writeEmbeddedJsonField(writer, allocator, "structured_output", structured_output);
    }
    if (content.error_code) |error_code| {
        try writer.print(",\"error_code\":{f}", .{std.json.fmt(error_code, .{})});
    }
    if (content.error_message) |error_message| {
        try writer.print(",\"error_message\":{f}", .{std.json.fmt(error_message, .{})});
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub const TaskProgressContent = struct {
    meta: MessageMetaView,
    task_id: []const u8,
    state: []const u8,
    percent: ?u8 = null,
    message: ?[]const u8 = null,
    structured_state: ?[]const u8 = null,
    eta_ms: ?i64 = null,
};

const VALID_TASK_PROGRESS_STATUSES = [_][]const u8{
    "queued",
    "running",
    "blocked",
    "waiting_input",
    "retrying",
};

const MAX_TASK_PROGRESS_PERCENT: u8 = 100;

fn isValidTaskProgressStatus(status: []const u8) bool {
    for (VALID_TASK_PROGRESS_STATUSES) |allowed| {
        if (std.mem.eql(u8, status, allowed)) return true;
    }
    return false;
}

pub fn serializeTaskProgress(allocator: std.mem.Allocator, content: TaskProgressContent) ![]u8 {
    if (!isValidTaskProgressStatus(content.state)) return error.InvalidTaskProgressStatus;
    if (content.percent) |percent| {
        if (percent > MAX_TASK_PROGRESS_PERCENT) return error.InvalidTaskProgressPercent;
    }

    var writer_buf: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer_buf.deinit();
    const writer = &writer_buf.writer;

    try writeEnvelopePrefix(writer, "task.progress", content.meta);
    try writer.print(",\"content\":{{\"task_id\":{f},\"state\":{f}", .{
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(content.state, .{}),
    });
    if (content.percent) |percent| {
        try writer.print(",\"percent\":{d}", .{percent});
    }
    if (content.message) |message| {
        try writer.print(",\"message\":{f}", .{std.json.fmt(message, .{})});
    }
    if (content.structured_state) |structured_state| {
        try writeEmbeddedJsonField(writer, allocator, "structured_state", structured_state);
    }
    if (content.eta_ms) |eta_ms| {
        try writer.print(",\"eta_ms\":{d}", .{eta_ms});
    }
    try writer.writeAll("}}");

    return writer_buf.toOwnedSlice();
}

pub const A2DMsgtype = enum {
    context_request,
    context_assign,
    context_invalidate,
    task_execute,
    task_accepted,
    task_progress,
    task_result,
    task_cancel,
    tool_execute,
    tool_accepted,
    tool_progress,
    tool_output,
    tool_result,
    tool_cancel,
    capability_list,
    capability_list_result,
    capability_describe,
    capability_describe_result,
    skill_catalog,
    skill_catalog_result,
    skill_entries,
    skill_entries_result,
    skill_entry_stat,
    skill_entry_stat_result,
    skill_entry_read,
    skill_entry_read_result,
    @"error",
    task_forward,
    unknown,
};

fn parseMsgtypeString(value: []const u8) A2DMsgtype {
    if (std.mem.eql(u8, value, "context.request")) return .context_request;
    if (std.mem.eql(u8, value, "context.assign")) return .context_assign;
    if (std.mem.eql(u8, value, "context.invalidate")) return .context_invalidate;
    if (std.mem.eql(u8, value, "task.execute")) return .task_execute;
    if (std.mem.eql(u8, value, "task.accepted")) return .task_accepted;
    if (std.mem.eql(u8, value, "task.progress")) return .task_progress;
    if (std.mem.eql(u8, value, "task.result")) return .task_result;
    if (std.mem.eql(u8, value, "task.cancel")) return .task_cancel;
    if (std.mem.eql(u8, value, "tool.execute")) return .tool_execute;
    if (std.mem.eql(u8, value, "tool.accepted")) return .tool_accepted;
    if (std.mem.eql(u8, value, "tool.progress")) return .tool_progress;
    if (std.mem.eql(u8, value, "tool.output")) return .tool_output;
    if (std.mem.eql(u8, value, "tool.result")) return .tool_result;
    if (std.mem.eql(u8, value, "tool.cancel")) return .tool_cancel;
    if (std.mem.eql(u8, value, "capability.list")) return .capability_list;
    if (std.mem.eql(u8, value, "capability.list.result")) return .capability_list_result;
    if (std.mem.eql(u8, value, "capability.describe")) return .capability_describe;
    if (std.mem.eql(u8, value, "capability.describe.result")) return .capability_describe_result;
    if (std.mem.eql(u8, value, "skill.catalog")) return .skill_catalog;
    if (std.mem.eql(u8, value, "skill.catalog.result")) return .skill_catalog_result;
    if (std.mem.eql(u8, value, "skill.entries")) return .skill_entries;
    if (std.mem.eql(u8, value, "skill.entries.result")) return .skill_entries_result;
    if (std.mem.eql(u8, value, "skill.entry.stat")) return .skill_entry_stat;
    if (std.mem.eql(u8, value, "skill.entry.stat.result")) return .skill_entry_stat_result;
    if (std.mem.eql(u8, value, "skill.entry.read")) return .skill_entry_read;
    if (std.mem.eql(u8, value, "skill.entry.read.result")) return .skill_entry_read_result;
    if (std.mem.eql(u8, value, "error")) return .@"error";
    if (std.mem.eql(u8, value, "task.forward")) return .task_forward;
    return .unknown;
}

pub const ParsedEnvelope = struct {
    version: u32,
    msgtype: A2DMsgtype,
    id: ?[]u8,
    agent_id: ?[]u8,
    lease_id: ?[]u8,
    reply_to: ?[]u8,
    causation_id: ?[]u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64,
    inner_content_json: []u8,
    legacy: bool,

    pub fn deinit(self: *ParsedEnvelope, allocator: std.mem.Allocator) void {
        if (self.id) |value| allocator.free(value);
        if (self.agent_id) |value| allocator.free(value);
        if (self.lease_id) |value| allocator.free(value);
        if (self.reply_to) |value| allocator.free(value);
        if (self.causation_id) |value| allocator.free(value);
        allocator.free(self.inner_content_json);
        self.* = .{
            .version = 0,
            .msgtype = .unknown,
            .id = null,
            .agent_id = null,
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 0,
            .attempt = 0,
            .deadline_ms = null,
            .inner_content_json = &.{},
            .legacy = false,
        };
    }
};

pub const ParsedEnvelopeHeader = struct {
    version: u32,
    msgtype: A2DMsgtype,
    msgtype_raw: []u8,
    id: ?[]u8,
    agent_id: ?[]u8,
    lease_id: ?[]u8,
    reply_to: ?[]u8,
    causation_id: ?[]u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64,
    legacy: bool,

    pub fn deinit(self: *ParsedEnvelopeHeader, allocator: std.mem.Allocator) void {
        allocator.free(self.msgtype_raw);
        if (self.id) |value| allocator.free(value);
        if (self.agent_id) |value| allocator.free(value);
        if (self.lease_id) |value| allocator.free(value);
        if (self.reply_to) |value| allocator.free(value);
        if (self.causation_id) |value| allocator.free(value);
        self.* = .{
            .version = 0,
            .msgtype = .unknown,
            .msgtype_raw = &.{},
            .id = null,
            .agent_id = null,
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 0,
            .attempt = 0,
            .deadline_ms = null,
            .legacy = false,
        };
    }
};

pub fn parseEnvelopeHeader(allocator: std.mem.Allocator, content_json: []const u8) !ParsedEnvelopeHeader {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return error.InvalidA2DEnvelope,
    };

    const msgtype_raw = getStringField(obj, "msgtype") orelse return error.MissingMsgtype;
    const msgtype = parseMsgtypeString(msgtype_raw);
    const owned_msgtype_raw = try allocator.dupe(u8, msgtype_raw);
    errdefer allocator.free(owned_msgtype_raw);

    const version_value = obj.get("v") orelse obj.get("version");
    const is_v1 = if (version_value) |value| blk: {
        const parsed_version = switch (value) {
            .integer => |integer| integer,
            .float => return error.InvalidA2DEnvelopeVersion,
            .string => |string| std.fmt.parseInt(i64, string, 10) catch return error.InvalidA2DEnvelopeVersion,
            else => return error.InvalidA2DEnvelopeVersion,
        };
        if (parsed_version != 1) return error.InvalidA2DEnvelopeVersion;
        break :blk true;
    } else false;

    if (is_v1 and obj.get("content") == null) return error.MissingA2DContent;

    const id: ?[]u8 = if (getStringField(obj, "id")) |value|
        try allocator.dupe(u8, value)
    else if (is_v1)
        return error.MissingA2DMessageId
    else
        try hashJsonId(allocator, content_json);
    errdefer if (id) |value| allocator.free(value);

    const agent_id = if (getStringField(obj, "agent_id") orelse getStringField(obj, "agentId")) |value|
        try allocator.dupe(u8, value)
    else if (is_v1)
        return error.MissingA2DAgentId
    else
        null;
    errdefer if (agent_id) |value| allocator.free(value);

    const lease_id = try dupeOptionalString(allocator, getStringField(obj, "lease_id") orelse getStringField(obj, "leaseId"));
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try dupeOptionalString(allocator, getStringField(obj, "reply_to") orelse getStringField(obj, "replyTo"));
    errdefer if (reply_to) |value| allocator.free(value);
    const causation_id = try dupeOptionalString(allocator, getStringField(obj, "causation_id") orelse getStringField(obj, "causationId"));
    errdefer if (causation_id) |value| allocator.free(value);

    const ts = try parseOptionalI64Field(obj, "ts") orelse if (is_v1) return error.MissingA2DTimestamp else 0;
    const attempt = try parseOptionalU32Field(obj, "attempt") orelse if (is_v1) return error.MissingA2DAttempt else 1;
    const deadline_ms = try parseOptionalI64Field(obj, "deadline_ms") orelse try parseOptionalI64Field(obj, "deadlineMs");

    return .{
        .version = if (is_v1) 1 else 1,
        .msgtype = msgtype,
        .msgtype_raw = owned_msgtype_raw,
        .id = id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .reply_to = reply_to,
        .causation_id = causation_id,
        .ts = ts,
        .attempt = attempt,
        .deadline_ms = deadline_ms,
        .legacy = !is_v1,
    };
}

pub fn parseEnvelope(allocator: std.mem.Allocator, content_json: []const u8) !ParsedEnvelope {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return error.InvalidA2DEnvelope,
    };

    const msgtype_raw = getStringField(obj, "msgtype") orelse return error.MissingMsgtype;
    const msgtype = parseMsgtypeString(msgtype_raw);
    if (msgtype == .unknown) return error.UnsupportedA2DMsgtype;

    const version_value = obj.get("v") orelse obj.get("version");
    const is_v1 = if (version_value) |value| blk: {
        const parsed_version = switch (value) {
            .integer => |integer| integer,
            .float => return error.InvalidA2DEnvelopeVersion,
            .string => |string| std.fmt.parseInt(i64, string, 10) catch return error.InvalidA2DEnvelopeVersion,
            else => return error.InvalidA2DEnvelopeVersion,
        };
        if (parsed_version != 1) return error.InvalidA2DEnvelopeVersion;
        break :blk true;
    } else false;

    const content_value = obj.get("content");
    if (is_v1 and content_value == null) return error.MissingA2DContent;

    const inner_content_json = if (content_value) |content|
        try std.json.Stringify.valueAlloc(allocator, content, .{})
    else
        try std.json.Stringify.valueAlloc(allocator, parsed.value, .{});
    errdefer allocator.free(inner_content_json);

    const id: ?[]u8 = if (getStringField(obj, "id")) |value|
        try allocator.dupe(u8, value)
    else if (is_v1)
        return error.MissingA2DMessageId
    else
        try hashJsonId(allocator, inner_content_json);
    errdefer if (id) |value| allocator.free(value);

    const agent_id = if (getStringField(obj, "agent_id") orelse getStringField(obj, "agentId")) |value|
        try allocator.dupe(u8, value)
    else if (is_v1)
        return error.MissingA2DAgentId
    else
        null;
    errdefer if (agent_id) |value| allocator.free(value);

    const lease_id = try dupeOptionalString(allocator, getStringField(obj, "lease_id") orelse getStringField(obj, "leaseId"));
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try dupeOptionalString(allocator, getStringField(obj, "reply_to") orelse getStringField(obj, "replyTo"));
    errdefer if (reply_to) |value| allocator.free(value);
    const causation_id = try dupeOptionalString(allocator, getStringField(obj, "causation_id") orelse getStringField(obj, "causationId"));
    errdefer if (causation_id) |value| allocator.free(value);

    const ts = try parseOptionalI64Field(obj, "ts") orelse if (is_v1) return error.MissingA2DTimestamp else 0;
    const attempt = try parseOptionalU32Field(obj, "attempt") orelse if (is_v1) return error.MissingA2DAttempt else 1;
    const deadline_ms = try parseOptionalI64Field(obj, "deadline_ms") orelse try parseOptionalI64Field(obj, "deadlineMs");

    return .{
        .version = if (is_v1) 1 else 1,
        .msgtype = msgtype,
        .id = id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .reply_to = reply_to,
        .causation_id = causation_id,
        .ts = ts,
        .attempt = attempt,
        .deadline_ms = deadline_ms,
        .inner_content_json = inner_content_json,
        .legacy = !is_v1,
    };
}

pub fn extractInnerContent(allocator: std.mem.Allocator, content_json: []const u8) ![]u8 {
    var envelope = try parseEnvelope(allocator, content_json);
    defer envelope.deinit(allocator);
    return try allocator.dupe(u8, envelope.inner_content_json);
}

pub fn parseMsgtype(allocator: std.mem.Allocator, content_json: []const u8) !A2DMsgtype {
    var envelope = try parseEnvelope(allocator, content_json);
    defer envelope.deinit(allocator);
    return envelope.msgtype;
}

test "runtime a2d_protocol rejects valid-json non-object envelopes" {
    const testing = std.testing;
    try testing.expectError(error.InvalidA2DEnvelope, extractInnerContent(testing.allocator,
        \\["not","an","object"]
    ));
}

test "runtime a2d_protocol still supports legacy flat envelopes" {
    const testing = std.testing;
    const inner = try extractInnerContent(testing.allocator,
        \\{"msgtype":"task.execute","prompt":"hello"}
    );
    defer testing.allocator.free(inner);

    try testing.expectEqualStrings("{\"msgtype\":\"task.execute\",\"prompt\":\"hello\"}", inner);
}

test "runtime a2d_protocol parses unknown msgtype headers for protocol errors" {
    const testing = std.testing;
    var parsed = try parseEnvelopeHeader(testing.allocator,
        \\{"v":1,"msgtype":"totally.unknown","id":"req-unknown","agent_id":"@agent:hs","ts":1,"attempt":1,"content":{}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.unknown, parsed.msgtype);
    try testing.expectEqualStrings("totally.unknown", parsed.msgtype_raw);
    try testing.expectEqualStrings("req-unknown", parsed.id.?);
    try testing.expectEqualStrings("@agent:hs", parsed.agent_id.?);
}

test "runtime a2d_protocol parses only the top-level envelope msgtype" {
    const testing = std.testing;
    try testing.expectEqual(A2DMsgtype.task_execute, try parseMsgtype(testing.allocator,
        \\{"content":{"msgtype":"tool.execute","prompt":"nested"},"msgtype":"task.execute"}
    ));
}

test "runtime a2d_protocol parses v1 task.execute envelope" {
    const testing = std.testing;
    var parsed = try parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.task_execute, parsed.msgtype);
    try testing.expectEqualStrings("a2d-1", parsed.id.?);
    try testing.expectEqualStrings("@agent:hs", parsed.agent_id.?);
    try testing.expectEqualStrings("lease-1", parsed.lease_id.?);
}

test "runtime a2d_protocol parses v1 task.cancel envelope" {
    const testing = std.testing;
    var parsed = try parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.cancel","id":"a2d-task-cancel-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"task_id":"task-1","reason":"superseded"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.task_cancel, parsed.msgtype);
    try testing.expectEqualStrings("a2d-task-cancel-1", parsed.id.?);
    try testing.expectEqualStrings("@agent:hs", parsed.agent_id.?);
    try testing.expectEqualStrings("lease-1", parsed.lease_id.?);
}

test "runtime a2d_protocol parses v1 tool.cancel envelope" {
    const testing = std.testing;
    var parsed = try parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"tool.cancel","id":"a2d-tool-cancel-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"call_id":"call-1","reason":"user_cancelled"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.tool_cancel, parsed.msgtype);
    try testing.expectEqualStrings("a2d-tool-cancel-1", parsed.id.?);
    try testing.expectEqualStrings("@agent:hs", parsed.agent_id.?);
    try testing.expectEqualStrings("lease-1", parsed.lease_id.?);
}

test "runtime a2d_protocol normalizes legacy task.execute payload" {
    const testing = std.testing;
    var parsed = try parseEnvelope(testing.allocator,
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"hello"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.task_execute, parsed.msgtype);
    try testing.expect(parsed.id != null);
    try testing.expectEqual(@as(u32, 1), parsed.version);
    try testing.expect(parsed.legacy);
    try testing.expectEqual(@as(i64, 0), parsed.ts);
    try testing.expectEqual(@as(u32, 1), parsed.attempt);
}

test "runtime a2d_protocol serializes tool.result v1 envelope" {
    const testing = std.testing;
    const meta = MessageMetaView{
        .id = "reply-1",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .ts = 1,
        .attempt = 1,
        .deadline_ms = null,
        .reply_to = "req-1",
        .causation_id = "req-1",
    };

    const json = try serializeToolResult(testing.allocator, .{
        .meta = meta,
        .call_id = "call-1",
        .status = .completed,
        .output_text = "ok",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expectEqualStrings("tool.result", root.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), root.get("v").?.integer);
    try testing.expectEqualStrings("reply-1", root.get("id").?.string);
    try testing.expectEqualStrings("@agent:hs", root.get("agent_id").?.string);
    try testing.expectEqual(@as(i64, 1), root.get("ts").?.integer);
    try testing.expectEqual(@as(i64, 1), root.get("attempt").?.integer);

    const content = root.get("content").?.object;
    try testing.expectEqualStrings("call-1", content.get("call_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("ok", content.get("output_text").?.string);
    try testing.expect(root.get("lease_id") == null);
    try testing.expectEqualStrings("req-1", root.get("reply_to").?.string);
    try testing.expectEqualStrings("req-1", root.get("causation_id").?.string);
}

test "runtime a2d_protocol serializes tool.progress v1 envelope" {
    const testing = std.testing;
    const json = try serializeToolProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-tool-progress",
            .agent_id = "@agent:hs",
            .reply_to = "req-tool-progress",
            .causation_id = "req-tool-progress",
            .ts = 2,
            .attempt = 1,
        },
        .call_id = "call-1",
        .state = "running",
        .percent = 50,
        .message = "streaming output",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("call-1", content.get("call_id").?.string);
    try testing.expectEqualStrings("running", content.get("state").?.string);
    try testing.expectEqual(@as(i64, 50), content.get("percent").?.integer);
    try testing.expectEqualStrings("streaming output", content.get("message").?.string);
}

test "runtime a2d_protocol serializes tool.output with JSON data" {
    const testing = std.testing;
    const json = try serializeToolOutput(testing.allocator, .{
        .meta = .{
            .id = "reply-tool-output",
            .agent_id = "@agent:hs",
            .reply_to = "req-tool-output",
            .causation_id = "req-tool-output",
            .ts = 3,
            .attempt = 1,
        },
        .call_id = "call-1",
        .seq = 2,
        .data = .{ .json = "{\"chunk\":\"pwd=/tmp\"}" },
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("call-1", content.get("call_id").?.string);
    try testing.expectEqual(@as(i64, 2), content.get("seq").?.integer);
    try testing.expectEqualStrings("json", content.get("kind").?.string);
    try testing.expectEqualStrings("pwd=/tmp", content.get("data").?.object.get("chunk").?.string);
}

test "runtime a2d_protocol serializes capability.list.result v1 envelope" {
    const testing = std.testing;
    const json = try serializeCapabilityListResult(testing.allocator, .{
        .meta = .{
            .id = "reply-cap-list",
            .agent_id = "@agent:hs",
            .lease_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
            .reply_to = "req-cap-list",
            .causation_id = "req-cap-list",
        },
        .capabilities = &.{
            .{
                .name = "shell",
                .kind = .tool,
                .summary = "Run shell commands",
                .direct_callable = true,
                .requires_agent = false,
                .invoke_via = "tool.execute",
                .invoke_name = "shell",
                .parameters_json = "{\"type\":\"object\"}",
            },
        },
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expectEqualStrings("capability.list.result", root.get("msgtype").?.string);
    const content = root.get("content").?.object;
    const capabilities = content.get("capabilities").?.array.items;
    try testing.expectEqual(@as(usize, 1), capabilities.len);
    try testing.expectEqualStrings("shell", capabilities[0].object.get("name").?.string);
    try testing.expectEqualStrings("tool.execute", capabilities[0].object.get("invoke_via").?.string);
    try testing.expectEqualStrings("shell", capabilities[0].object.get("invoke_name").?.string);
    try testing.expectEqualStrings("object", capabilities[0].object.get("parameters_json").?.object.get("type").?.string);
}

test "runtime a2d_protocol serializes skill capability routing and version metadata" {
    const testing = std.testing;
    const json = try serializeCapabilityDescribeResult(testing.allocator, .{
        .meta = .{
            .id = "reply-cap-skill",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
            .reply_to = "req-cap-skill",
            .causation_id = "cause-1",
        },
        .capability = .{
            .name = "Cloud Docs",
            .kind = .skill,
            .summary = "Visible cloud skill available to this device runtime",
            .direct_callable = false,
            .requires_agent = true,
            .invoke_via = "task.execute",
            .invoke_name = null,
            .skill_id = "cloud-docs",
            .manifest_version = "skill_01J",
            .files_manifest_version = "files_01J",
            .parameters_json = null,
        },
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    const content = root.get("content").?.object;
    try testing.expectEqualStrings("Cloud Docs", content.get("name").?.string);
    try testing.expectEqualStrings("task.execute", content.get("invoke_via").?.string);
    try testing.expectEqualStrings("cloud-docs", content.get("skill_id").?.string);
    try testing.expectEqualStrings("skill_01J", content.get("manifest_version").?.string);
    try testing.expectEqualStrings("files_01J", content.get("files_manifest_version").?.string);
    try testing.expect(content.get("parameters_json") != null);
    try testing.expectEqual(@as(usize, 0), content.get("parameters_json").?.object.count());
}

test "parseSkillCatalogContent accepts include_optional_entries" {
    const testing = std.testing;
    const content = try parseSkillCatalogContent(testing.allocator,
        \\{"include_optional_entries":true}
    );
    try testing.expect(content.include_optional_entries);
}

test "parseSkillEntriesContent accepts snake_case and camelCase" {
    const testing = std.testing;

    var snake_case = try parseSkillEntriesContent(testing.allocator,
        \\{"skill_id":"local-helper","entry_path":"docs"}
    );
    defer snake_case.deinit(testing.allocator);
    try testing.expectEqualStrings("local-helper", snake_case.skill_id);
    try testing.expectEqualStrings("docs", snake_case.entry_path);

    var camel_case = try parseSkillEntriesContent(testing.allocator,
        \\{"skillId":"local-helper","entryPath":"docs/guide.md"}
    );
    defer camel_case.deinit(testing.allocator);
    try testing.expectEqualStrings("local-helper", camel_case.skill_id);
    try testing.expectEqualStrings("docs/guide.md", camel_case.entry_path);
}

test "serializeSkillCatalogResult emits v1 skill catalog shape" {
    const testing = std.testing;
    const json = try serializeSkillCatalogResult(testing.allocator, .{
        .meta = .{
            .id = "reply-skill-catalog",
            .agent_id = "@agent:hs",
            .reply_to = "req-skill-catalog",
            .causation_id = "req-skill-catalog",
            .ts = 4,
            .attempt = 1,
        },
        .catalog_version = "catalog-v1",
        .skills = &.{
            .{
                .skill_id = "local-helper",
                .summary = "Local helper skill",
                .execution_mode = .remote_skill,
                .invoke_via = "tool.execute",
                .invoke_name = "skill:local-helper",
                .guaranteed_entries = &.{ "SKILL.md" },
                .optional_entry_roots = &.{ "docs" },
                .manifest_version = "1.2.3",
                .files_manifest_version = "files-v1",
            },
        },
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expectEqualStrings("skill.catalog.result", root.get("msgtype").?.string);
    const content = root.get("content").?.object;
    try testing.expectEqualStrings("catalog-v1", content.get("catalog_version").?.string);
    const skill = content.get("skills").?.array.items[0].object;
    try testing.expectEqualStrings("local-helper", skill.get("skill_id").?.string);
    try testing.expectEqualStrings("tool.execute", skill.get("invoke_via").?.string);
    try testing.expectEqualStrings("skill:local-helper", skill.get("invoke_name").?.string);
}

test "serializeSkillEntriesResult emits direct child entries" {
    const testing = std.testing;
    const json = try serializeSkillEntriesResult(testing.allocator, .{
        .meta = .{
            .id = "reply-skill-entries",
            .agent_id = "@agent:hs",
            .reply_to = "req-skill-entries",
            .causation_id = "req-skill-entries",
            .ts = 5,
            .attempt = 1,
        },
        .skill_id = "local-helper",
        .entry_path = "docs",
        .entries = &.{
            .{ .entry_path = "docs/guide.md", .entry_kind = .file },
        },
        .files_manifest_version = "files-v1",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("local-helper", content.get("skill_id").?.string);
    try testing.expectEqualStrings("docs", content.get("entry_path").?.string);
    try testing.expectEqualStrings("docs/guide.md", content.get("entries").?.array.items[0].object.get("entry_path").?.string);
}

test "serializeSkillEntryStatResult emits stat metadata" {
    const testing = std.testing;
    const json = try serializeSkillEntryStatResult(testing.allocator, .{
        .meta = .{
            .id = "reply-skill-stat",
            .agent_id = "@agent:hs",
            .reply_to = "req-skill-stat",
            .causation_id = "req-skill-stat",
            .ts = 6,
            .attempt = 1,
        },
        .skill_id = "local-helper",
        .entry_path = "docs/guide.md",
        .entry_kind = .file,
        .content_type = "text/markdown",
        .content_encoding = null,
        .size_bytes = 42,
        .etag = "etag-1",
        .files_manifest_version = "files-v1",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("file", content.get("entry_kind").?.string);
    try testing.expectEqualStrings("text/markdown", content.get("content_type").?.string);
    try testing.expectEqual(@as(i64, 42), content.get("size_bytes").?.integer);
}

test "serializeSkillEntryReadResult emits full file content" {
    const testing = std.testing;
    const json = try serializeSkillEntryReadResult(testing.allocator, .{
        .meta = .{
            .id = "reply-skill-read",
            .agent_id = "@agent:hs",
            .reply_to = "req-skill-read",
            .causation_id = "req-skill-read",
            .ts = 7,
            .attempt = 1,
        },
        .skill_id = "local-helper",
        .entry_path = "docs/guide.md",
        .content_type = "text/markdown",
        .content_encoding = null,
        .content = "# Guide",
        .etag = "etag-2",
        .files_manifest_version = "files-v1",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("# Guide", content.get("content").?.string);
    try testing.expectEqualStrings("etag-2", content.get("etag").?.string);
}

test "runtime a2d_protocol parses context.invalidate content" {
    const testing = std.testing;
    var content = try parseContextInvalidateContent(testing.allocator,
        \\{"lease_id":"lease-1","reason":"rotated"}
    );
    defer content.deinit(testing.allocator);

    try testing.expectEqualStrings("lease-1", content.lease_id.?);
    try testing.expectEqualStrings("rotated", content.reason.?);
}

test "runtime a2d_protocol parses capability.list content with skill visibility flags" {
    const testing = std.testing;
    const content = try parseCapabilityListContent(testing.allocator,
        \\{"include_tools":true,"include_skills":true,"include_device_caps":false}
    );

    try testing.expect(content.include_tools);
    try testing.expect(content.include_skills);
    try testing.expect(!content.include_device_caps);
}

test "runtime a2d_protocol rejects fractional envelope metadata and missing v1 fields" {
    const testing = std.testing;

    try testing.expectError(error.InvalidA2DEnvelopeVersion, parseEnvelope(testing.allocator,
        \\{"v":1.5,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.InvalidA2DEnvelope, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1.5,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.InvalidA2DEnvelope, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1,"attempt":1.5,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.InvalidA2DEnvelope, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1,"attempt":1,"deadline_ms":2.5,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.MissingA2DMessageId, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","agent_id":"@agent:hs","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.MissingA2DAgentId, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.MissingA2DTimestamp, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.MissingA2DAttempt, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1,"content":{"task_id":"task-1","prompt":"hello"}}
    ));
    try testing.expectError(error.MissingA2DContent, parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","ts":1,"attempt":1}
    ));
}

fn expectContextAssignParseError(content_json: []const u8, expected_error: anytype) !void {
    const testing = std.testing;
    const result = parseContextAssignContent(testing.allocator, content_json);
    if (result) |content| {
        var mutable = content;
        mutable.deinit(testing.allocator);
        return error.TestExpectedError;
    } else |err| {
        try testing.expectEqual(expected_error, err);
    }
}

test "parseContextAssignContent rejects malformed expires_at delimiters and accepts timezone offsets" {
    const testing = std.testing;

    try expectContextAssignParseError(
        "{\"agent\":{\"id\":\"agent-a\",\"apiKey\":\"sk-live\",\"provider\":\"openai\",\"model\":\"gpt-4.1\"},\"expires_at\":\"2026/04/07 12:30:00\"}",
        error.InvalidIso8601,
    );

    var content = try parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-07T12:30:00+01:00"}
    );
    defer content.deinit(testing.allocator);

    try testing.expect(content.expires_at_ms > 0);
}

test "parseContextAssignContent accepts millisecond UTC expires_at" {
    const testing = std.testing;

    var content = try parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-07T12:30:00.000Z"}
    );
    defer content.deinit(testing.allocator);

    try testing.expect(content.expires_at_ms > 0);
}

test "parseContextAssignContent maps cloud provider ids into local runtime ids" {
    const testing = std.testing;

    var google_content = try parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"google","model":"gemini-3.1-pro-preview"},"expires_at":"2026-04-07T12:30:00Z"}
    );
    defer google_content.deinit(testing.allocator);
    try testing.expectEqualStrings("gemini", google_content.provider);

    var kimi_content = try parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"kimi-coding","model":"k2p5"},"expires_at":"2026-04-07T12:30:00Z"}
    );
    defer kimi_content.deinit(testing.allocator);
    try testing.expectEqualStrings("kimi-code", kimi_content.provider);
}

test "parseContextAssignContent rejects impossible expires_at numeric values" {
    const testing = std.testing;

    try testing.expectError(error.InvalidIso8601, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-13-01T00:00:00Z"}
    ));
    try testing.expectError(error.InvalidIso8601, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-31T00:00:00Z"}
    ));
    try testing.expectError(error.InvalidIso8601, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2025-02-29T00:00:00Z"}
    ));
    try testing.expectError(error.InvalidIso8601, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"expires_at":"2026-04-07T25:61:61Z"}
    ));
}

test "parseContextAssignContent rejects malformed sts shapes" {
    const testing = std.testing;

    try testing.expectError(error.InvalidStsPayload, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"sts":"bad-shape","expires_at":"2026-04-07T12:30:00Z"}
    ));
    try testing.expectError(error.InvalidStsPayload, parseContextAssignContent(testing.allocator,
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"sts":{"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}},"expires_at":"2026-04-07T12:30:00Z"}
    ));
}

test "parseContextAssignContent rejects malformed agent shape" {
    try expectContextAssignParseError(
        \\{"agent":"not-an-object","agentId":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1","expires_at":"2026-04-07T12:30:00Z"}
    ,
        error.InvalidAgentShape,
    );
}

test "parseContextAssignContent rejects malformed soul shape" {
    try expectContextAssignParseError(
        \\{"agent":{"id":"agent-a","apiKey":"sk-live","provider":"openai","model":"gpt-4.1"},"soul":{"text":"not-a-string"},"expires_at":"2026-04-07T12:30:00Z"}
    ,
        error.InvalidSoulShape,
    );
}

test "parseTaskExecuteContent rejects unsupported delegation mode" {
    const testing = std.testing;
    const result = parseTaskExecuteContent(testing.allocator,
        \\{"task_id":"task-1","prompt":"hello","delegation":{"mode":"remote_only"}}
    );
    if (result) |content| {
        var mutable = content;
        mutable.deinit(testing.allocator);
        return error.TestExpectedError;
    } else |err| {
        try testing.expectEqual(error.InvalidTaskExecuteDelegationMode, err);
    }
}

test "parseTaskCancelContent accepts v1 task cancel payload" {
    const testing = std.testing;

    var content = try parseTaskCancelContent(testing.allocator,
        \\{"task_id":"task-1","reason":"superseded"}
    );
    defer content.deinit(testing.allocator);

    try testing.expectEqualStrings("task-1", content.task_id);
    try testing.expectEqualStrings("superseded", content.reason.?);
}

test "parseToolCancelContent accepts snake_case and camelCase call ids" {
    const testing = std.testing;

    var snake_case = try parseToolCancelContent(testing.allocator,
        \\{"call_id":"call-1","reason":"user_cancelled"}
    );
    defer snake_case.deinit(testing.allocator);
    try testing.expectEqualStrings("call-1", snake_case.call_id);
    try testing.expectEqualStrings("user_cancelled", snake_case.reason.?);

    var camel_case = try parseToolCancelContent(testing.allocator,
        \\{"callId":"call-2"}
    );
    defer camel_case.deinit(testing.allocator);
    try testing.expectEqualStrings("call-2", camel_case.call_id);
    try testing.expect(camel_case.reason == null);
}

test "serializeTaskResult emits v1 task.result envelope" {
    const testing = std.testing;
    const json = try serializeTaskResult(testing.allocator, .{
        .meta = .{
            .id = "reply-task-1",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-1",
            .causation_id = "req-1",
            .ts = 1,
            .attempt = 1,
        },
        .task_id = "task-1",
        .status = .completed,
        .output_text = "done",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    try testing.expectEqualStrings("task.result", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    try testing.expect(obj.get("id") != null);
    try testing.expect(obj.get("agent_id") != null);
    try testing.expect(obj.get("reply_to") != null);
    try testing.expect(obj.get("causation_id") != null);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("done", content.get("output_text").?.string);
    try testing.expect(content.get("structured_output") == null);
    try testing.expect(content.get("error_code") == null);
    try testing.expect(content.get("error_message") == null);
}

test "serializeTaskResult embeds structured_output as JSON value" {
    const testing = std.testing;
    const json = try serializeTaskResult(testing.allocator, .{
        .meta = .{
            .id = "reply-task-structured",
            .agent_id = "@agent:hs",
            .reply_to = "req-structured",
            .causation_id = "req-structured",
            .ts = 3,
            .attempt = 1,
        },
        .task_id = "task-structured",
        .status = .completed,
        .output_text = null,
        .structured_output = "{\"summary\":\"done\"}",
        .error_code = null,
        .error_message = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const content = parsed.value.object.get("content").?.object;
    try testing.expect(content.get("structured_output") != null);
    try testing.expectEqualStrings("done", content.get("structured_output").?.object.get("summary").?.string);
}

test "serializeError emits details field instead of details_json" {
    const testing = std.testing;
    const json = try serializeError(testing.allocator, .{
        .meta = .{
            .id = "reply-error-1",
            .agent_id = "@agent:hs",
            .reply_to = "req-1",
            .causation_id = "cause-1",
            .ts = 1,
            .attempt = 1,
        },
        .code = "idempotency_conflict",
        .message = "duplicate request id reused with different payload",
        .retryable = false,
        .related_id = "req-1",
        .details = "{\"stored_payload_hash\":\"abc\",\"incoming_payload_hash\":\"def\"}",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const content = parsed.value.object.get("content").?.object;
    try testing.expect(content.get("details") != null);
    try testing.expect(content.get("details_json") == null);
    try testing.expectEqualStrings("abc", content.get("details").?.object.get("stored_payload_hash").?.string);
}

test "serializeTaskProgress emits v1 task.progress envelope" {
    const testing = std.testing;
    const json = try serializeTaskProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-task-2",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-2",
            .causation_id = "req-2",
            .ts = 2,
            .attempt = 1,
        },
        .task_id = "task-2",
        .state = "running",
        .percent = 45,
        .message = "halfway",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    try testing.expectEqualStrings("task.progress", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    try testing.expect(obj.get("id") != null);
    try testing.expect(obj.get("agent_id") != null);
    try testing.expect(obj.get("reply_to") != null);
    try testing.expect(obj.get("causation_id") != null);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-2", content.get("task_id").?.string);
    try testing.expectEqualStrings("running", content.get("state").?.string);
    try testing.expectEqual(@as(i64, 45), content.get("percent").?.integer);
    try testing.expectEqualStrings("halfway", content.get("message").?.string);
}

test "serializeTaskProgress allows omitted percent and embeds structured_state as JSON value" {
    const testing = std.testing;
    const json = try serializeTaskProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-task-optional-percent",
            .agent_id = "@agent:hs",
            .reply_to = "req-progress-optional",
            .causation_id = "req-progress-optional",
            .ts = 5,
            .attempt = 1,
        },
        .task_id = "task-optional-percent",
        .state = "blocked",
        .percent = null,
        .message = "waiting for input",
        .structured_state = "{\"phase\":\"input\"}",
        .eta_ms = 15000,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const content = parsed.value.object.get("content").?.object;
    try testing.expect(content.get("percent") == null);
    try testing.expectEqualStrings("input", content.get("structured_state").?.object.get("phase").?.string);
    try testing.expectEqual(@as(i64, 15000), content.get("eta_ms").?.integer);
}

test "serializeTaskProgress rejects unsupported status values" {
    const testing = std.testing;
    // Regression: outbound task.progress must reject terminal statuses locally.
    try testing.expectError(error.InvalidTaskProgressStatus, serializeTaskProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-task-3",
            .agent_id = "@agent:hs",
            .ts = 3,
            .attempt = 1,
        },
        .task_id = "task-2",
        .state = "completed",
        .percent = 45,
        .message = null,
    }));

    // Regression: outbound task.progress must not accept legacy non-v1 states.
    try testing.expectError(error.InvalidTaskProgressStatus, serializeTaskProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-task-legacy-state",
            .agent_id = "@agent:hs",
            .ts = 3,
            .attempt = 1,
        },
        .task_id = "task-2",
        .state = "pending",
        .percent = 45,
        .message = null,
    }));
}

test "serializeTaskProgress rejects percent above protocol range" {
    const testing = std.testing;
    // Regression: outbound task.progress must not emit percent values above 100.
    try testing.expectError(error.InvalidTaskProgressPercent, serializeTaskProgress(testing.allocator, .{
        .meta = .{
            .id = "reply-task-4",
            .agent_id = "@agent:hs",
            .ts = 4,
            .attempt = 1,
        },
        .task_id = "task-2",
        .state = "running",
        .percent = 101,
        .message = null,
    }));
}

test "serializeContextRequest emits v1 context.request envelope" {
    const testing = std.testing;
    const with_reason = try serializeContextRequest(testing.allocator, .{
        .meta = .{
            .id = "ctx-1",
            .agent_id = "@agent:hs",
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
        },
        .reason = "initial",
        .known_lease_id = "lease-1",
    });
    defer testing.allocator.free(with_reason);
    try testing.expect(std.mem.indexOf(u8, with_reason, "\"reason\":\"initial\"") != null);
    try testing.expect(std.mem.indexOf(u8, with_reason, "\"v\":1") != null);
    try testing.expect(std.mem.indexOf(u8, with_reason, "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, with_reason, "\"agent_id\":\"@agent:hs\"") != null);
    try testing.expect(std.mem.indexOf(u8, with_reason, "\"known_lease_id\":\"lease-1\"") != null);

    const without_reason = try serializeContextRequest(testing.allocator, .{
        .meta = .{
            .id = "ctx-2",
            .agent_id = "@agent:hs",
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 2,
            .attempt = 1,
            .deadline_ms = null,
        },
    });
    defer testing.allocator.free(without_reason);
    try testing.expectEqualStrings(
        "{\"v\":1,\"msgtype\":\"context.request\",\"id\":\"ctx-2\",\"agent_id\":\"@agent:hs\",\"ts\":2,\"attempt\":1,\"content\":{}}",
        without_reason,
    );
}

test "serializeContextRequest preserves recovery reason" {
    const testing = std.testing;
    const json = try serializeContextRequest(testing.allocator, .{
        .meta = .{
            .id = "ctx-3",
            .agent_id = "@agent:hs",
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 3,
            .attempt = 1,
            .deadline_ms = null,
        },
        .reason = "recovery",
    });
    defer testing.allocator.free(json);

    try testing.expect(std.mem.indexOf(u8, json, "\"reason\":\"recovery\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"msgtype\":\"context.request\"") != null);
}
