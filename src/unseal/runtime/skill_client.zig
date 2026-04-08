const std = @import("std");
const memory_client_mod = @import("memory_client.zig");
pub const SendRequestFn = memory_client_mod.SendRequestFn;

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn parseOptionalStringValue(allocator: std.mem.Allocator, value: std.json.Value) !?[]u8 {
    return switch (value) {
        .null => null,
        .string => |s| try allocator.dupe(u8, s),
        else => return error.InvalidSkillResponse,
    };
}

fn appendUrlEncoded(writer: anytype, text: []const u8) !void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try writer.writeByte(c);
        } else {
            const upper = "0123456789ABCDEF";
            try writer.writeAll(&.{ '%', upper[(c >> 4) & 0x0F], upper[c & 0x0F] });
        }
    }
}

fn buildEncodedPath(allocator: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    const writer = out.writer(allocator);
    for (parts, 0..) |part, index| {
        if ((index & 1) == 0) {
            try writer.writeAll(part);
        } else {
            try appendUrlEncoded(writer, part);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn parseRequiredStringValue(allocator: std.mem.Allocator, value: ?std.json.Value, missing_error: anyerror, invalid_error: anyerror) ![]u8 {
    const json_value = value orelse return missing_error;
    return switch (json_value) {
        .string => |s| try allocator.dupe(u8, s),
        else => return invalid_error,
    };
}

fn freeStringListPrefix(allocator: std.mem.Allocator, values: [][]u8, prefix_len: usize) void {
    for (values[0..prefix_len]) |value| allocator.free(value);
    allocator.free(values);
}

fn parseStringArrayValue(allocator: std.mem.Allocator, value: std.json.Value) ![][]u8 {
    const array = switch (value) {
        .array => |items| items,
        else => return error.InvalidSkillResponse,
    };

    var out = try allocator.alloc([]u8, array.items.len);
    var index: usize = 0;
    errdefer freeStringListPrefix(allocator, out, index);

    for (array.items) |item| {
        out[index] = switch (item) {
            .string => |s| try allocator.dupe(u8, s),
            else => return error.InvalidSkillResponse,
        };
        index += 1;
    }

    return out;
}

fn parseOptionalStringArrayValue(allocator: std.mem.Allocator, value: ?std.json.Value) !?[][]u8 {
    if (value) |json_value| {
        return switch (json_value) {
            .null => null,
            .array => try parseStringArrayValue(allocator, json_value),
            else => return error.InvalidSkillResponse,
        };
    }
    return null;
}

pub const SkillVisibility = enum {
    private,
    public,
    shared,
};

pub const SkillRecord = struct {
    id: []u8,
    original_skill_id: ?[]u8,
    name: []u8,
    description: ?[]u8,
    visibility: SkillVisibility,
    metadata_json: ?[]u8,
    created_at: []u8,
    updated_at: []u8,
    s3_keys: ?[][]u8 = null,

    pub fn deinit(self: *SkillRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        if (self.original_skill_id) |value| allocator.free(value);
        allocator.free(self.name);
        if (self.description) |value| allocator.free(value);
        if (self.metadata_json) |value| allocator.free(value);
        allocator.free(self.created_at);
        allocator.free(self.updated_at);
        if (self.s3_keys) |values| {
            for (values) |value| allocator.free(value);
            allocator.free(values);
        }
        self.* = undefined;
    }
};

pub const AgentAvailableSkillsResponse = struct {
    skills: []SkillRecord,

    pub fn deinit(self: *AgentAvailableSkillsResponse, allocator: std.mem.Allocator) void {
        for (self.skills) |*skill| skill.deinit(allocator);
        allocator.free(self.skills);
        self.* = undefined;
    }
};

pub const SkillDetailResponse = struct {
    skill: SkillRecord,
    presigned_urls: ?[][]u8,
    preupload_urls: ?[][]u8,
    predelete_urls: ?[][]u8,

    pub fn deinit(self: *SkillDetailResponse, allocator: std.mem.Allocator) void {
        self.skill.deinit(allocator);
        if (self.presigned_urls) |values| {
            for (values) |value| allocator.free(value);
            allocator.free(values);
        }
        if (self.preupload_urls) |values| {
            for (values) |value| allocator.free(value);
            allocator.free(values);
        }
        if (self.predelete_urls) |values| {
            for (values) |value| allocator.free(value);
            allocator.free(values);
        }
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

pub const StorageStsTokenResponse = struct {
    credentials: StsCredentials,
    minio_mode: bool,
    s3_config: S3Config,

    pub fn deinit(self: *StorageStsTokenResponse, allocator: std.mem.Allocator) void {
        self.credentials.deinit(allocator);
        self.s3_config.deinit(allocator);
        self.* = undefined;
    }
};

pub const StorageStsTokenRequest = struct {
    scope: []const u8,
    duration_seconds: ?u32 = null,
    agent_id: ?[]const u8 = null,
    actions: ?[]const []const u8 = null,
};

pub const SkillClient = struct {
    allocator: std.mem.Allocator,
    transport_ctx: *anyopaque,
    send_request: SendRequestFn,

    pub fn init(allocator: std.mem.Allocator, transport_ctx: *anyopaque, send_request: SendRequestFn) SkillClient {
        return .{
            .allocator = allocator,
            .transport_ctx = transport_ctx,
            .send_request = send_request,
        };
    }

    fn parseSkillVisibility(raw: []const u8) !SkillVisibility {
        return std.meta.stringToEnum(SkillVisibility, raw) orelse error.InvalidSkillVisibility;
    }

    fn parseSkillRecord(self: *SkillClient, obj: std.json.ObjectMap, require_s3_keys: bool) !SkillRecord {
        const id = try parseRequiredStringValue(self.allocator, obj.get("id"), error.MissingSkillId, error.InvalidSkillResponse);
        errdefer self.allocator.free(id);

        const original_skill_id = if (obj.contains("originalSkillId")) blk: {
            const value = try parseOptionalStringValue(self.allocator, obj.get("originalSkillId").?);
            break :blk value;
        } else return error.MissingSkillOriginalSkillId;
        errdefer if (original_skill_id) |value| self.allocator.free(value);

        const name = try parseRequiredStringValue(self.allocator, obj.get("name"), error.MissingSkillName, error.InvalidSkillResponse);
        errdefer self.allocator.free(name);

        const description = if (obj.contains("description")) blk: {
            const value = try parseOptionalStringValue(self.allocator, obj.get("description").?);
            break :blk value;
        } else return error.MissingSkillDescription;
        errdefer if (description) |value| self.allocator.free(value);

        const visibility_raw = try parseRequiredStringValue(self.allocator, obj.get("visibility"), error.MissingSkillVisibility, error.InvalidSkillResponse);
        defer self.allocator.free(visibility_raw);
        const visibility = try parseSkillVisibility(visibility_raw);

        const metadata_json = if (obj.contains("metadata")) blk: {
            const value = obj.get("metadata").?;
            break :blk switch (value) {
                .null => null,
                else => try std.json.Stringify.valueAlloc(self.allocator, value, .{}),
            };
        } else return error.MissingSkillMetadata;
        errdefer if (metadata_json) |value| self.allocator.free(value);

        const created_at = try parseRequiredStringValue(self.allocator, obj.get("createdAt"), error.MissingSkillCreatedAt, error.InvalidSkillResponse);
        errdefer self.allocator.free(created_at);

        const updated_at = try parseRequiredStringValue(self.allocator, obj.get("updatedAt"), error.MissingSkillUpdatedAt, error.InvalidSkillResponse);
        errdefer self.allocator.free(updated_at);

        const s3_keys = if (obj.contains("s3Keys")) blk: {
            const value = obj.get("s3Keys").?;
            break :blk switch (value) {
                .null => null,
                .array => try parseStringArrayValue(self.allocator, value),
                else => return error.InvalidSkillResponse,
            };
        } else if (require_s3_keys) return error.MissingSkillS3Keys else null;
        errdefer if (s3_keys) |values| {
            for (values) |value| self.allocator.free(value);
            self.allocator.free(values);
        };

        return .{
            .id = id,
            .original_skill_id = original_skill_id,
            .name = name,
            .description = description,
            .visibility = visibility,
            .metadata_json = metadata_json,
            .created_at = created_at,
            .updated_at = updated_at,
            .s3_keys = s3_keys,
        };
    }

    fn parseSkillList(self: *SkillClient, body_json: []const u8, require_s3_keys: bool) !AgentAvailableSkillsResponse {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body_json, .{});
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.InvalidSkillResponse,
        };

        const skills_value = obj.get("skills") orelse return error.MissingSkillList;
        const skills_array = switch (skills_value) {
            .array => |items| items,
            else => return error.InvalidSkillResponse,
        };

        var skills = try self.allocator.alloc(SkillRecord, skills_array.items.len);
        var index: usize = 0;
        errdefer {
            for (skills[0..index]) |*skill| skill.deinit(self.allocator);
            self.allocator.free(skills);
        }

        for (skills_array.items) |item| {
            const skill_obj = switch (item) {
                .object => |value| value,
                else => return error.InvalidSkillResponse,
            };
            skills[index] = try self.parseSkillRecord(skill_obj, require_s3_keys);
            index += 1;
        }

        return .{ .skills = skills };
    }

    fn parseSkillDetail(self: *SkillClient, body_json: []const u8) !SkillDetailResponse {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body_json, .{});
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.InvalidSkillResponse,
        };

        const skill_value = obj.get("skill") orelse return error.MissingSkill;
        const skill_obj = switch (skill_value) {
            .object => |value| value,
            else => return error.InvalidSkillResponse,
        };

        const skill = try self.parseSkillRecord(skill_obj, false);
        errdefer {
            var owned_skill = skill;
            owned_skill.deinit(self.allocator);
        }

        const presigned_urls = if (obj.contains("presignedUrls")) blk: {
            const value = obj.get("presignedUrls").?;
            break :blk switch (value) {
                .array => try parseStringArrayValue(self.allocator, value),
                else => return error.InvalidSkillResponse,
            };
        } else return error.MissingSkillPresignedUrls;
        errdefer {
            for (presigned_urls) |value| self.allocator.free(value);
            self.allocator.free(presigned_urls);
        }

        const preupload_urls = try parseOptionalStringArrayValue(self.allocator, obj.get("preuploadUrls"));
        errdefer if (preupload_urls) |values| {
            for (values) |value| self.allocator.free(value);
            self.allocator.free(values);
        };

        const predelete_urls = try parseOptionalStringArrayValue(self.allocator, obj.get("predeleteUrls"));
        errdefer if (predelete_urls) |values| {
            for (values) |value| self.allocator.free(value);
            self.allocator.free(values);
        };

        return .{
            .skill = skill,
            .presigned_urls = presigned_urls,
            .preupload_urls = preupload_urls,
            .predelete_urls = predelete_urls,
        };
    }

    fn parseStorageStsToken(self: *SkillClient, body_json: []const u8) !StorageStsTokenResponse {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body_json, .{});
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.InvalidStorageStsTokenResponse,
        };

        const credentials_value = obj.get("credentials") orelse return error.MissingStorageStsCredentials;
        const credentials_obj = switch (credentials_value) {
            .object => |value| value,
            else => return error.InvalidStorageStsTokenResponse,
        };

        const s3_config_value = obj.get("s3Config") orelse return error.MissingStorageStsS3Config;
        const s3_config_obj = switch (s3_config_value) {
            .object => |value| value,
            else => return error.InvalidStorageStsTokenResponse,
        };

        const minio_mode_value = obj.get("minioMode") orelse return error.MissingStorageStsMinioMode;
        const minio_mode = switch (minio_mode_value) {
            .bool => |value| value,
            else => return error.InvalidStorageStsTokenResponse,
        };

        var access_key_id: ?[]u8 = try parseRequiredStringValue(self.allocator, credentials_obj.get("accessKeyId"), error.MissingStorageStsAccessKeyId, error.InvalidStorageStsTokenResponse);
        errdefer if (access_key_id) |value| self.allocator.free(value);
        var secret_access_key: ?[]u8 = try parseRequiredStringValue(self.allocator, credentials_obj.get("secretAccessKey"), error.MissingStorageStsSecretAccessKey, error.InvalidStorageStsTokenResponse);
        errdefer if (secret_access_key) |value| self.allocator.free(value);
        var session_token: ?[]u8 = try parseRequiredStringValue(self.allocator, credentials_obj.get("sessionToken"), error.MissingStorageStsSessionToken, error.InvalidStorageStsTokenResponse);
        errdefer if (session_token) |value| self.allocator.free(value);
        var expiration: ?[]u8 = try parseRequiredStringValue(self.allocator, credentials_obj.get("expiration"), error.MissingStorageStsExpiration, error.InvalidStorageStsTokenResponse);
        errdefer if (expiration) |value| self.allocator.free(value);

        var credentials = StsCredentials{
            .access_key_id = access_key_id.?,
            .secret_access_key = secret_access_key.?,
            .session_token = session_token.?,
            .expiration = expiration.?,
        };
        access_key_id = null;
        secret_access_key = null;
        session_token = null;
        expiration = null;
        errdefer credentials.deinit(self.allocator);

        var endpoint: ?[]u8 = try parseRequiredStringValue(self.allocator, s3_config_obj.get("endpoint"), error.MissingStorageStsEndpoint, error.InvalidStorageStsTokenResponse);
        errdefer if (endpoint) |value| self.allocator.free(value);
        var region: ?[]u8 = try parseRequiredStringValue(self.allocator, s3_config_obj.get("region"), error.MissingStorageStsRegion, error.InvalidStorageStsTokenResponse);
        errdefer if (region) |value| self.allocator.free(value);
        var bucket: ?[]u8 = try parseRequiredStringValue(self.allocator, s3_config_obj.get("bucket"), error.MissingStorageStsBucket, error.InvalidStorageStsTokenResponse);
        errdefer if (bucket) |value| self.allocator.free(value);
        var prefix: ?[]u8 = try parseRequiredStringValue(self.allocator, s3_config_obj.get("prefix"), error.MissingStorageStsPrefix, error.InvalidStorageStsTokenResponse);
        errdefer if (prefix) |value| self.allocator.free(value);

        var s3_config = S3Config{
            .endpoint = endpoint.?,
            .region = region.?,
            .bucket = bucket.?,
            .prefix = prefix.?,
        };
        endpoint = null;
        region = null;
        bucket = null;
        prefix = null;
        errdefer s3_config.deinit(self.allocator);

        return .{
            .credentials = credentials,
            .minio_mode = minio_mode,
            .s3_config = s3_config,
        };
    }

    fn buildStorageStsTokenBody(self: *SkillClient, request: StorageStsTokenRequest) ![]u8 {
        if (request.scope.len == 0) return error.MissingStorageStsScope;

        var buf: std.ArrayListUnmanaged(u8) = .empty;
        defer buf.deinit(self.allocator);
        const writer = buf.writer(self.allocator);

        try writer.print("{{\"scope\":{f}", .{std.json.fmt(request.scope, .{})});
        if (request.duration_seconds) |duration| {
            try writer.print(",\"durationSeconds\":{d}", .{duration});
        }
        if (request.agent_id) |agent_id| {
            try writer.print(",\"agentId\":{f}", .{std.json.fmt(agent_id, .{})});
        }
        if (request.actions) |actions| {
            try writer.writeAll(",\"actions\":[");
            for (actions, 0..) |action, index| {
                if (index != 0) try writer.writeByte(',');
                try writer.print("{f}", .{std.json.fmt(action, .{})});
            }
            try writer.writeByte(']');
        }
        try writer.writeByte('}');

        return buf.toOwnedSlice(self.allocator);
    }

    pub fn listAgentAvailableSkills(self: *SkillClient, agent_id: []const u8) !AgentAvailableSkillsResponse {
        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/agents/", agent_id, "/available-skills" });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "GET", path, null);
        defer self.allocator.free(response_body);
        return self.parseSkillList(response_body, true);
    }

    pub fn getSkill(self: *SkillClient, skill_id: []const u8) !SkillDetailResponse {
        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/skills/", skill_id });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "GET", path, null);
        defer self.allocator.free(response_body);
        return self.parseSkillDetail(response_body);
    }

    pub fn getStorageStsToken(self: *SkillClient, request: StorageStsTokenRequest) !StorageStsTokenResponse {
        const body_json = try self.buildStorageStsTokenBody(request);
        defer self.allocator.free(body_json);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "POST", "/chatbot/v1/storage/sts_token", body_json);
        defer self.allocator.free(response_body);
        return self.parseStorageStsToken(response_body);
    }
};

const CaptureState = struct {
    allocator: std.mem.Allocator,
    body: []const u8 = "{}",
    status: u16 = 200,
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    body_copy: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.body_copy) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(_: *anyopaque, allocator: std.mem.Allocator, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
    const state = capture_state orelse return error.MissingCaptureState;
    if (state.method) |value| state.allocator.free(value);
    if (state.url) |value| state.allocator.free(value);
    if (state.body_copy) |value| state.allocator.free(value);

    state.method = try state.allocator.dupe(u8, method);
    state.url = try state.allocator.dupe(u8, path);
    state.body_copy = if (body_json) |body| try state.allocator.dupe(u8, body) else null;
    return try allocator.dupe(u8, state.body);
}

test "SkillClient lists agent available skills with download refs" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"skills\":[{\"id\":\"skill-1\",\"originalSkillId\":null,\"name\":\"Notes\",\"description\":\"Docs\",\"visibility\":\"public\",\"metadata\":{\"kind\":\"docs\"},\"createdAt\":\"2026-04-07T12:00:00Z\",\"updatedAt\":\"2026-04-07T12:05:00Z\",\"s3Keys\":[\"https://example.com/doc.md\"]}]}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);

    var response = try skill_client.listAgentAvailableSkills("@agent:hs");
    defer response.deinit(testing.allocator);

    try testing.expectEqualStrings("GET", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/agents/%40agent%3Ahs/available-skills", state.url.?);
    try testing.expectEqual(@as(usize, 1), response.skills.len);
    try testing.expectEqualStrings("skill-1", response.skills[0].id);
    try testing.expectEqualStrings("https://example.com/doc.md", response.skills[0].s3_keys.?[0]);
    try testing.expect(std.mem.containsAtLeast(u8, response.skills[0].metadata_json.?, 1, "\"kind\""));
}

test "SkillClient gets skill detail and download refs" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"skill\":{\"id\":\"skill-2\",\"originalSkillId\":\"base-1\",\"name\":\"Planner\",\"description\":null,\"visibility\":\"shared\",\"metadata\":null,\"createdAt\":\"2026-04-07T12:00:00Z\",\"updatedAt\":\"2026-04-07T12:05:00Z\"},\"presignedUrls\":[\"https://download.example/skill.md\"],\"preuploadUrls\":[\"https://upload.example/skill.md\"],\"predeleteUrls\":[]}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);

    var response = try skill_client.getSkill("skill-2");
    defer response.deinit(testing.allocator);

    try testing.expectEqualStrings("GET", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/skills/skill-2", state.url.?);
    try testing.expectEqualStrings("skill-2", response.skill.id);
    try testing.expectEqualStrings("base-1", response.skill.original_skill_id.?);
    try testing.expect(response.skill.s3_keys == null);
    const presigned_urls = response.presigned_urls.?;
    const preupload_urls = response.preupload_urls.?;
    try testing.expectEqualStrings("https://download.example/skill.md", presigned_urls[0]);
    try testing.expectEqualStrings("https://upload.example/skill.md", preupload_urls[0]);
}

test "SkillClient parses storage sts token surface" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"credentials\":{\"accessKeyId\":\"AKIA\",\"secretAccessKey\":\"SECRET\",\"sessionToken\":\"TOKEN\",\"expiration\":\"2026-04-07T13:00:00Z\"},\"minioMode\":false,\"s3Config\":{\"endpoint\":\"https://s3.example.com\",\"region\":\"us-east-1\",\"bucket\":\"agents\",\"prefix\":\"agents/agent-a/\"}}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);

    const actions = [_][]const u8{ "get-object", "put-object" };
    var response = try skill_client.getStorageStsToken(.{
        .scope = "agent",
        .duration_seconds = 900,
        .agent_id = "@agent:hs",
        .actions = actions[0..],
    });
    defer response.deinit(testing.allocator);

    try testing.expectEqualStrings("POST", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/storage/sts_token", state.url.?);
    try testing.expectEqualStrings("{\"scope\":\"agent\",\"durationSeconds\":900,\"agentId\":\"@agent:hs\",\"actions\":[\"get-object\",\"put-object\"]}", state.body_copy.?);
    try testing.expectEqualStrings("AKIA", response.credentials.access_key_id);
    try testing.expect(!response.minio_mode);
    try testing.expectEqualStrings("agents", response.s3_config.bucket);
}

test "SkillClient parseSkillRecord rejects malformed s3Keys entries" {
    const testing = std.testing;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"id":"skill-1","originalSkillId":"base-1","name":"Notes","description":"Docs","visibility":"public","metadata":{"kind":"docs"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["https://example.com/doc.md",123]}
    , .{});
    defer parsed.deinit();

    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);
    // Regression: malformed s3Keys must unwind previously duplicated fields.
    try testing.expectError(error.InvalidSkillResponse, skill_client.parseSkillRecord(parsed.value.object, true));
}

test "SkillClient parseSkillDetail rejects malformed download refs" {
    const testing = std.testing;
    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);

    // Regression: malformed presignedUrls must release the already parsed skill.
    try testing.expectError(error.InvalidSkillResponse, skill_client.parseSkillDetail(
        \\{"skill":{"id":"skill-2","originalSkillId":"base-1","name":"Planner","description":null,"visibility":"shared","metadata":null,"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z"},"presignedUrls":["https://download.example/skill.md",123],"preuploadUrls":["https://upload.example/skill.md"],"predeleteUrls":[]}
    ));
}

test "SkillClient parseStorageStsToken rejects malformed s3 config" {
    const testing = std.testing;
    var skill_client = SkillClient.init(testing.allocator, undefined, captureTransport);

    // Regression: malformed s3Config fields must free partially parsed STS strings.
    try testing.expectError(error.InvalidStorageStsTokenResponse, skill_client.parseStorageStsToken(
        \\{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T13:00:00Z"},"minioMode":false,"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":123}}
    ));
}
