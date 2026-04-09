const std = @import("std");
const types = @import("types.zig");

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
    if (value) |slice| {
        if (slice.len == 0) return null;
        return try allocator.dupe(u8, slice);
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

fn deriveThreadIdFromContentObject(
    allocator: std.mem.Allocator,
    obj: std.json.ObjectMap,
) !?[]u8 {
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

fn deriveThreadIdFromContentValue(
    allocator: std.mem.Allocator,
    value: std.json.Value,
) !?[]u8 {
    return switch (value) {
        .object => |obj| try deriveThreadIdFromContentObject(allocator, obj),
        .string => |json| blk: {
            const parsed = std.json.parseFromSlice(std.json.Value, allocator, json, .{
                .ignore_unknown_fields = true,
            }) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => break :blk null,
            };
            defer parsed.deinit();
            break :blk switch (parsed.value) {
                .object => |obj| try deriveThreadIdFromContentObject(allocator, obj),
                else => null,
            };
        },
        else => null,
    };
}

fn hashJsonId(allocator: std.mem.Allocator, json: []const u8) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(json, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
}

pub const D2DPayload = types.D2DPayload;
pub const TaskExecuteContent = types.TaskExecuteCommand;
pub const ContextAssignContent = types.ContextAssignCommand;
pub const ToolExecuteContent = types.ToolExecuteCommand;
pub const CapabilityDescribeRequestContent = types.CapabilityDescribeCommand;
pub const CapabilityListRequestContent = types.CapabilityListCommand;
pub const ContextInvalidateContent = types.ContextInvalidateCommand;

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
    const thread_id = try deriveThreadIdFromContentValue(allocator, content_value);
    errdefer if (thread_id) |thread| allocator.free(thread);

    return .{
        .room_id = room_id,
        .event_type = event_type,
        .content_json = content_json,
        .thread_id = thread_id,
    };
}

pub fn parseD2DPayload(allocator: std.mem.Allocator, json: []const u8) !D2DPayload {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
    return try parseD2DPayloadValue(allocator, parsed.value);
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
    const task_id = if (task_id_raw) |value| try allocator.dupe(u8, value) else null;
    errdefer if (task_id) |value| allocator.free(value);

    const d2d_payload = if (obj.get("d2d_payload")) |value|
        try parseD2DPayloadValue(allocator, value)
    else
        null;
    errdefer if (d2d_payload) |*value| value.deinit(allocator);

    return .{
        .task_id = task_id,
        .prompt = prompt,
        .d2d_payload = d2d_payload,
    };
}

fn parseIso8601ToMs(s: []const u8) !i64 {
    if (s.len < 20) return error.InvalidIso8601;
    if (s[4] != '-' or s[7] != '-' or s[10] != 'T' or s[13] != ':' or s[16] != ':') {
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

    return (local_s - offset_seconds) * 1000 + fraction_ms;
}

fn parseStsPayload(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !?types.StsPayload {
    const sts_value = obj.get("sts") orelse return null;
    const sts_obj = switch (sts_value) {
        .object => |value| value,
        else => return error.InvalidStsPayload,
    };

    const creds_value = sts_obj.get("credentials") orelse return error.InvalidStsPayload;
    const creds_obj = switch (creds_value) {
        .object => |value| value,
        else => return error.InvalidStsPayload,
    };

    const s3_value = sts_obj.get("s3Config") orelse return error.InvalidStsPayload;
    const s3_obj = switch (s3_value) {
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

    const agent_obj = if (obj.get("agent")) |value|
        switch (value) {
            .object => |o| o,
            else => return error.InvalidAgentShape,
        }
    else
        null;

    const agent_id_raw = if (agent_obj) |ao|
        getStringField(ao, "id") orelse getStringField(obj, "agentId")
    else
        getStringField(obj, "agentId");
    const api_key_raw = if (agent_obj) |ao|
        getStringField(ao, "apiKey") orelse getStringField(obj, "apiKey")
    else
        getStringField(obj, "apiKey");
    const base_url_raw = if (agent_obj) |ao|
        getStringField(ao, "baseUrl") orelse getStringField(obj, "baseUrl")
    else
        getStringField(obj, "baseUrl");
    const provider_raw = if (agent_obj) |ao|
        getStringField(ao, "provider") orelse getStringField(obj, "provider")
    else
        getStringField(obj, "provider");
    const model_raw = if (agent_obj) |ao|
        getStringField(ao, "model") orelse getStringField(obj, "model")
    else
        getStringField(obj, "model");

    const agent_id = try allocator.dupe(u8, agent_id_raw orelse return error.MissingAgentId);
    errdefer allocator.free(agent_id);
    const api_key = try dupeOptionalString(allocator, api_key_raw);
    errdefer if (api_key) |value| allocator.free(value);
    const base_url = try dupeOptionalString(allocator, base_url_raw);
    errdefer if (base_url) |value| allocator.free(value);
    const provider = try allocator.dupe(u8, mapCloudProviderId(provider_raw orelse return error.MissingProvider));
    errdefer allocator.free(provider);
    const model = try allocator.dupe(u8, model_raw orelse return error.MissingModel);
    errdefer allocator.free(model);

    const soul = if (obj.get("soul")) |value|
        switch (value) {
            .string => |s| try allocator.dupe(u8, s),
            .null => null,
            else => return error.InvalidSoulShape,
        }
    else
        null;
    errdefer if (soul) |value| allocator.free(value);

    var sts = try parseStsPayload(allocator, obj);
    errdefer if (sts) |*value| value.deinit(allocator);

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

    const d2d_payload = if (obj.get("d2d_payload")) |value|
        try parseD2DPayloadValue(allocator, value)
    else
        null;
    errdefer if (d2d_payload) |*value| value.deinit(allocator);

    return .{
        .call_id = call_id,
        .tool_name = tool_name,
        .arguments_json = arguments_json,
        .d2d_payload = d2d_payload,
    };
}

fn parseTaskCancelContent(allocator: std.mem.Allocator, json: []const u8) !types.TaskCancelCommand {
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

fn parseContextRequestContent(allocator: std.mem.Allocator, json: []const u8) !types.ContextRequestCommand {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.InvalidContextRequestContent,
    };

    return .{
        .reason = try dupeOptionalString(allocator, getStringField(obj, "reason")),
        .known_lease_id = try dupeOptionalString(allocator, getStringField(obj, "known_lease_id")),
        .want_memory_sync = try parseOptionalBoolField(obj, "want_memory_sync"),
        .want_skill_index = try parseOptionalBoolField(obj, "want_skill_index"),
    };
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
    if (std.mem.eql(u8, value, "error")) return .@"error";
    if (std.mem.eql(u8, value, "task.forward")) return .task_forward;
    return .unknown;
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
        self.* = undefined;
    }
};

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

    const inner_content_json = if (content_value) |value|
        try std.json.Stringify.valueAlloc(allocator, value, .{})
    else
        try std.json.Stringify.valueAlloc(allocator, parsed.value, .{});
    errdefer allocator.free(inner_content_json);

    const id: []u8 = if (getStringField(obj, "id")) |value|
        try allocator.dupe(u8, value)
    else if (is_v1)
        return error.MissingA2DMessageId
    else
        try hashJsonId(allocator, inner_content_json);
    errdefer allocator.free(id);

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
        .version = 1,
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

fn initCommandMeta(
    allocator: std.mem.Allocator,
    envelope: ParsedEnvelope,
    fallback_agent_id: ?[]const u8,
) !types.CommandMeta {
    const message_id = try allocator.dupe(u8, envelope.id orelse return error.MissingA2DMessageId);
    errdefer allocator.free(message_id);
    const effective_agent_id = envelope.agent_id orelse fallback_agent_id orelse return error.MissingA2DAgentId;
    const agent_id = try allocator.dupe(u8, effective_agent_id);
    errdefer allocator.free(agent_id);

    const lease_id = try dupeOptionalString(allocator, envelope.lease_id);
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try dupeOptionalString(allocator, envelope.reply_to);
    errdefer if (reply_to) |value| allocator.free(value);
    const causation_id = try dupeOptionalString(allocator, envelope.causation_id);
    errdefer if (causation_id) |value| allocator.free(value);

    return .{
        .message_id = message_id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .reply_to = reply_to,
        .causation_id = causation_id,
        .ts = envelope.ts,
        .attempt = envelope.attempt,
        .deadline_ms = envelope.deadline_ms,
    };
}

pub fn parseCommand(allocator: std.mem.Allocator, content_json: []const u8) !types.A2DCommand {
    var envelope = try parseEnvelope(allocator, content_json);
    defer envelope.deinit(allocator);

    return switch (envelope.msgtype) {
        .context_request => blk: {
            var payload = try parseContextRequestContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .context_request = payload } };
        },
        .context_assign => blk: {
            var payload = try parseContextAssignContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, payload.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .context_assign = payload } };
        },
        .context_invalidate => blk: {
            var payload = try parseContextInvalidateContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .context_invalidate = payload } };
        },
        .task_execute => blk: {
            var payload = try parseTaskExecuteContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .task_execute = payload } };
        },
        .task_cancel => blk: {
            var payload = try parseTaskCancelContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .task_cancel = payload } };
        },
        .tool_execute => blk: {
            var payload = try parseToolExecuteContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .tool_execute = payload } };
        },
        .capability_list => blk: {
            const payload = try parseCapabilityListContent(allocator, envelope.inner_content_json);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .capability_list = payload } };
        },
        .capability_describe => blk: {
            var payload = try parseCapabilityDescribeContent(allocator, envelope.inner_content_json);
            errdefer payload.deinit(allocator);
            const meta = try initCommandMeta(allocator, envelope, envelope.agent_id);
            errdefer meta.deinit(allocator);
            break :blk .{ .meta = meta, .payload = .{ .capability_describe = payload } };
        },
        else => error.UnsupportedA2DMsgtype,
    };
}

test "parseEnvelope parses v1 task.execute to typed command" {
    const testing = std.testing;

    var command = try parseCommand(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","lease_id":"lease-1","reply_to":"req-0","causation_id":"req-0","ts":123,"attempt":2,"content":{"task_id":"task-1","prompt":"hello"}}
    );
    defer command.deinit(testing.allocator);

    try testing.expectEqualStrings("a2d-1", command.meta.message_id);
    try testing.expectEqualStrings("@agent:hs", command.meta.agent_id);
    try testing.expectEqualStrings("lease-1", command.meta.lease_id.?);
    try testing.expectEqualStrings("req-0", command.meta.reply_to.?);
    try testing.expectEqualStrings("req-0", command.meta.causation_id.?);
    try testing.expectEqual(@as(i64, 123), command.meta.ts);
    try testing.expectEqual(@as(u32, 2), command.meta.attempt);
    try testing.expectEqual(types.CommandKind.task_execute, std.meta.activeTag(command.payload));
    try testing.expectEqualStrings("task-1", command.payload.task_execute.task_id.?);
    try testing.expectEqualStrings("hello", command.payload.task_execute.prompt);
}

test "parseEnvelope normalizes legacy context.assign content" {
    const testing = std.testing;

    var command = try parseCommand(testing.allocator,
        \\{"msgtype":"context.assign","agent":{"id":"@agent:test","apiKey":"","baseUrl":"","provider":"google","model":"gemini-3.1-pro-preview"},"soul":"You are local","expires_at":"2026-04-07T12:00:00Z"}
    );
    defer command.deinit(testing.allocator);

    try testing.expect(command.meta.lease_id == null);
    try testing.expectEqualStrings("@agent:test", command.meta.agent_id);
    try testing.expectEqual(@as(i64, 0), command.meta.ts);
    try testing.expectEqual(@as(u32, 1), command.meta.attempt);
    try testing.expectEqual(types.CommandKind.context_assign, std.meta.activeTag(command.payload));
    try testing.expectEqualStrings("@agent:test", command.payload.context_assign.agent_id);
    try testing.expect(command.payload.context_assign.api_key == null);
    try testing.expect(command.payload.context_assign.base_url == null);
    try testing.expectEqualStrings("gemini", command.payload.context_assign.provider);
    try testing.expectEqualStrings("gemini-3.1-pro-preview", command.payload.context_assign.model);
    try testing.expectEqualStrings("You are local", command.payload.context_assign.soul.?);
    try testing.expect(command.payload.context_assign.expires_at_ms > 0);
}
