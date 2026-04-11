//! api_unseal.zig — keepsecret.io custom Matrix API endpoints.
//!
//! Thin wrapper around `/chatbot/v1/*` endpoints documented by
//! https://keepsecret.io/docs/swagger.json. This intentionally keeps the
//! Matrix-specific transport/auth in one place while returning owned raw JSON
//! for most responses.

const std = @import("std");
const client_mod = @import("client.zig");

const JSON_CONTENT_TYPE = "application/json";

pub const UnsealApiClient = struct {
    client: *client_mod.MatrixClient,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, client: *client_mod.MatrixClient) UnsealApiClient {
        return .{ .client = client, .allocator = allocator };
    }

    pub fn listAgents(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/agents", null);
    }

    pub fn createAgent(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/agents", body_json);
    }

    pub fn listAgentProviders(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/agents/providers", null);
    }

    pub fn getAgent(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent }, null);
    }

    pub fn updateAgent(self: *UnsealApiClient, agent: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/agents/", agent }, body_json);
    }

    pub fn getAgentAccessToken(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/access_token" }, null);
    }

    pub fn getAgentInvitedRooms(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/invited_rooms" }, null);
    }

    pub fn joinAgentRoom(self: *UnsealApiClient, agent: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/agents/", agent, "/join" }, body_json);
    }

    pub fn getAgentRooms(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/rooms" }, null);
    }

    pub fn leaveAgentRoom(self: *UnsealApiClient, agent: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/agents/", agent, "/leave" }, body_json);
    }

    pub fn getAgentRoomMessages(
        self: *UnsealApiClient,
        agent: []const u8,
        room_id: []const u8,
        query_suffix: ?[]const u8,
    ) ![]u8 {
        return self.requestEncodedPathWithQuery(
            "GET",
            &.{ "/chatbot/v1/agents/", agent, "/rooms/", room_id, "/messages" },
            query_suffix,
            null,
        );
    }

    pub fn getAgentWorkingMemory(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/working-memory" }, null);
    }

    pub fn updateAgentWorkingMemory(self: *UnsealApiClient, agent: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/agents/", agent, "/working-memory" }, body_json);
    }

    pub fn getPagepeekCreds(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/pagepeek_creds", null);
    }

    pub fn listPublicSkills(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/skills/public", null);
    }

    pub fn listSkills(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/skills", null);
    }

    pub fn createSkill(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/skills", body_json);
    }

    pub fn updateSkill(self: *UnsealApiClient, skill_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/skills/", skill_id }, body_json);
    }

    pub fn deleteSkill(self: *UnsealApiClient, skill_id: []const u8) ![]u8 {
        return self.requestEncodedPath("DELETE", &.{ "/chatbot/v1/skills/", skill_id }, null);
    }

    pub fn getSkill(self: *UnsealApiClient, skill_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/skills/", skill_id }, null);
    }

    pub fn getAgentSkills(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/skills" }, null);
    }

    pub fn getAgentAvailableSkills(self: *UnsealApiClient, agent: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/agents/", agent, "/available-skills" }, null);
    }

    pub fn addAgentSkill(self: *UnsealApiClient, agent: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/agents/", agent, "/skills/add" }, body_json);
    }

    pub fn listVault(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/vault", null);
    }

    pub fn createVaultEntry(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/vault", body_json);
    }

    pub fn getVaultEntry(self: *UnsealApiClient, key: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/vault/", key }, null);
    }

    pub fn patchVaultEntry(self: *UnsealApiClient, key: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PATCH", &.{ "/chatbot/v1/vault/", key }, body_json);
    }

    pub fn deleteVaultEntry(self: *UnsealApiClient, key: []const u8) ![]u8 {
        return self.requestEncodedPath("DELETE", &.{ "/chatbot/v1/vault/", key }, null);
    }

    pub fn getVaultGrant(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/vault/grant", null);
    }

    pub fn updateVaultGrant(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("PUT", "/chatbot/v1/vault/grant", body_json);
    }

    pub fn getVaultSecrets(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/vault/secrets", body_json);
    }

    pub fn getRoomInfo(self: *UnsealApiClient, room_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/rooms/", room_id, "/info" }, null);
    }

    pub fn getRoomMembers(self: *UnsealApiClient, room_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/rooms/", room_id, "/members" }, null);
    }

    pub fn getMessages(self: *UnsealApiClient, room_id: []const u8, query_suffix: ?[]const u8) ![]u8 {
        return self.requestEncodedPathWithQuery("GET", &.{ "/chatbot/v1/messages/", room_id }, query_suffix, null);
    }

    pub fn sendMessage(self: *UnsealApiClient, room_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/messages/", room_id }, body_json);
    }

    pub fn editMessage(self: *UnsealApiClient, room_id: []const u8, event_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/messages/", room_id, "/", event_id }, body_json);
    }

    pub fn deleteMessage(self: *UnsealApiClient, room_id: []const u8, event_id: []const u8) ![]u8 {
        return self.requestEncodedPath("DELETE", &.{ "/chatbot/v1/messages/", room_id, "/", event_id }, null);
    }

    pub fn getMedia(self: *UnsealApiClient, room_id: []const u8, event_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/media/", room_id, "/", event_id }, null);
    }

    pub fn decryptMedia(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/media/decrypt", body_json);
    }

    pub fn uploadMedia(self: *UnsealApiClient, room_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/upload/", room_id }, body_json);
    }

    pub fn createStream(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/stream", body_json);
    }

    pub fn subscribeStream(self: *UnsealApiClient, stream_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/stream/", stream_id }, null);
    }

    pub fn getWorkflowStream(self: *UnsealApiClient, task_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/stream/workflow/", task_id }, null);
    }

    pub fn getWorkflowWebsocket(self: *UnsealApiClient, task_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/ws/workflow/", task_id }, null);
    }

    pub fn createSchedule(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/schedules", body_json);
    }

    pub fn listSchedules(self: *UnsealApiClient) ![]u8 {
        return self.requestJson("GET", "/chatbot/v1/schedules", null);
    }

    pub fn getSchedule(self: *UnsealApiClient, schedule_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/schedules/", schedule_id }, null);
    }

    pub fn updateSchedule(self: *UnsealApiClient, schedule_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/schedules/", schedule_id }, body_json);
    }

    pub fn deleteSchedule(self: *UnsealApiClient, schedule_id: []const u8) ![]u8 {
        return self.requestEncodedPath("DELETE", &.{ "/chatbot/v1/schedules/", schedule_id }, null);
    }

    pub fn updateScheduleStatus(self: *UnsealApiClient, schedule_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("POST", &.{ "/chatbot/v1/schedules/", schedule_id, "/status" }, body_json);
    }

    pub fn getStorageStsToken(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/storage/sts_token", body_json);
    }

    pub fn getStoragePresignedUploadUrls(self: *UnsealApiClient, body_json: []const u8) ![]u8 {
        return self.requestJson("POST", "/chatbot/v1/storage/presigned-upload-urls", body_json);
    }

    pub fn getRoomWorkingMemory(self: *UnsealApiClient, room_id: []const u8) ![]u8 {
        return self.requestEncodedPath("GET", &.{ "/chatbot/v1/rooms/", room_id, "/working-memory" }, null);
    }

    pub fn updateRoomWorkingMemory(self: *UnsealApiClient, room_id: []const u8, body_json: []const u8) ![]u8 {
        return self.requestEncodedPath("PUT", &.{ "/chatbot/v1/rooms/", room_id, "/working-memory" }, body_json);
    }

    pub fn requestPath(self: *UnsealApiClient, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
        return self.request(method, path, body_json, if (body_json != null) JSON_CONTENT_TYPE else null);
    }

    fn requestJson(self: *UnsealApiClient, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
        return self.request(method, path, body_json, if (body_json != null) JSON_CONTENT_TYPE else null);
    }

    fn requestEncodedPath(
        self: *UnsealApiClient,
        method: []const u8,
        parts: []const []const u8,
        body_json: ?[]const u8,
    ) ![]u8 {
        const path = try buildEncodedPath(self.allocator, parts);
        defer self.allocator.free(path);
        return self.request(method, path, body_json, if (body_json != null) JSON_CONTENT_TYPE else null);
    }

    fn requestEncodedPathWithQuery(
        self: *UnsealApiClient,
        method: []const u8,
        parts: []const []const u8,
        query_suffix: ?[]const u8,
        body_json: ?[]const u8,
    ) ![]u8 {
        const path = try buildEncodedPath(self.allocator, parts);
        defer self.allocator.free(path);
        if (query_suffix) |suffix| {
            const with_query = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ path, suffix });
            defer self.allocator.free(with_query);
            return self.request(method, with_query, body_json, if (body_json != null) JSON_CONTENT_TYPE else null);
        }
        return self.request(method, path, body_json, if (body_json != null) JSON_CONTENT_TYPE else null);
    }

    fn request(
        self: *UnsealApiClient,
        method: []const u8,
        path: []const u8,
        body: ?[]const u8,
        content_type: ?[]const u8,
    ) ![]u8 {
        const url = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ self.client.base_url, path });
        defer self.allocator.free(url);

        var headers_list: std.ArrayListUnmanaged([2][]const u8) = .empty;
        defer headers_list.deinit(self.allocator);
        if (content_type) |value| {
            try headers_list.append(self.allocator, .{ "Content-Type", value });
        }

        const headers = try headers_list.toOwnedSlice(self.allocator);
        defer self.allocator.free(headers);

        const response = try self.client.sendAuthorizedRaw(.{
            .method = method,
            .url = url,
            .body = body,
        }, headers);
        if (response.status < 200 or response.status >= 300) {
            self.allocator.free(response.body);
            return error.UnsealApiRequestFailed;
        }
        return response.body;
    }
};

pub fn looksLikeMatrixUserId(selector: []const u8) bool {
    return selector.len > 0 and selector[0] == '@' and std.mem.indexOfScalar(u8, selector, ':') != null;
}

pub fn selectAgentUserId(
    allocator: std.mem.Allocator,
    agents_json: []const u8,
    selector: []const u8,
) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, agents_json, .{});
    defer parsed.deinit();

    const selected = try selectAgentUserIdFromValue(allocator, parsed.value, selector);
    return selected orelse error.AgentNotFound;
}

pub fn listAgentUserIds(
    allocator: std.mem.Allocator,
    agents_json: []const u8,
) ![][]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, agents_json, .{});
    defer parsed.deinit();

    var out: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (out.items) |value| allocator.free(value);
        out.deinit(allocator);
    }

    try collectAgentUserIds(allocator, &out, parsed.value);
    return out.toOwnedSlice(allocator);
}

fn selectAgentUserIdFromValue(
    allocator: std.mem.Allocator,
    value: std.json.Value,
    selector: []const u8,
) !?[]u8 {
    return switch (value) {
        .array => |items| blk: {
            for (items.items) |item| {
                if (try selectAgentUserIdFromValue(allocator, item, selector)) |user_id| {
                    break :blk user_id;
                }
            }
            break :blk null;
        },
        .object => |obj| blk: {
            if (obj.get("agents")) |agents| {
                if (try selectAgentUserIdFromValue(allocator, agents, selector)) |user_id| {
                    break :blk user_id;
                }
            }
            if (obj.get("items")) |items| {
                if (try selectAgentUserIdFromValue(allocator, items, selector)) |user_id| {
                    break :blk user_id;
                }
            }

            if (!agentMatchesSelector(obj, selector)) break :blk null;

            const user_id = deriveAgentUserId(allocator, obj) catch |err| switch (err) {
                error.MissingAgentLocalpart, error.MissingServerName => break :blk null,
                else => return err,
            };
            break :blk user_id;
        },
        else => error.ExpectedJsonObject,
    };
}

fn collectAgentUserIds(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged([]u8),
    value: std.json.Value,
) !void {
    switch (value) {
        .array => |items| {
            for (items.items) |item| try collectAgentUserIds(allocator, out, item);
        },
        .object => |obj| {
            if (obj.get("agents")) |agents| try collectAgentUserIds(allocator, out, agents);
            if (obj.get("items")) |items| try collectAgentUserIds(allocator, out, items);

            const user_id = deriveAgentUserId(allocator, obj) catch |err| switch (err) {
                error.MissingAgentLocalpart, error.MissingServerName => return,
                else => return err,
            };
            errdefer allocator.free(user_id);

            for (out.items) |existing| {
                if (std.mem.eql(u8, existing, user_id)) return;
            }
            try out.append(allocator, user_id);
        },
        else => {},
    }
}


fn agentMatchesSelector(obj: std.json.ObjectMap, selector: []const u8) bool {
    if (jsonStringField(obj, "user_id")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "matrix_user_id")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "matrixUserId")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "localpart")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "bot_name")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "display_name")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "provider_agent_id")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "providerAgentId")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }
    if (jsonStringField(obj, "name")) |value| {
        if (std.mem.eql(u8, value, selector)) return true;
    }

    if (obj.get("id")) |id_value| {
        switch (id_value) {
            .integer => |id| {
                var id_buf: [32]u8 = undefined;
                const text = std.fmt.bufPrint(&id_buf, "{}", .{id}) catch return false;
                if (std.mem.eql(u8, text, selector)) return true;
            },
            .string => |id| if (std.mem.eql(u8, id, selector)) return true,
            else => {},
        }
    }

    return false;
}

fn deriveAgentUserId(allocator: std.mem.Allocator, obj: std.json.ObjectMap) ![]u8 {
    if (jsonStringField(obj, "user_id")) |user_id| {
        return allocator.dupe(u8, user_id);
    }
    if (jsonStringField(obj, "matrix_user_id")) |user_id| {
        return allocator.dupe(u8, user_id);
    }
    if (jsonStringField(obj, "matrixUserId")) |user_id| {
        return allocator.dupe(u8, user_id);
    }

    const localpart = jsonStringField(obj, "localpart") orelse jsonStringField(obj, "bot_name") orelse return error.MissingAgentLocalpart;
    const server_name = jsonStringField(obj, "server_name") orelse return error.MissingServerName;
    return std.fmt.allocPrint(allocator, "@{s}:{s}", .{ localpart, server_name });
}

fn jsonStringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |string| string,
        else => null,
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
    var out = std.ArrayListUnmanaged(u8).empty;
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

const CaptureState = struct {
    allocator: std.mem.Allocator,
    status: u16 = 200,
    body: []const u8 = "{}",
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    auth_header: ?[]u8 = null,
    content_type_header: ?[]u8 = null,
    body_copy: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.auth_header) |value| self.allocator.free(value);
        if (self.content_type_header) |value| self.allocator.free(value);
        if (self.body_copy) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = capture_state orelse return error.MissingCaptureState;
    if (state.method) |value| state.allocator.free(value);
    if (state.url) |value| state.allocator.free(value);
    if (state.auth_header) |value| state.allocator.free(value);
    if (state.content_type_header) |value| state.allocator.free(value);
    if (state.body_copy) |value| state.allocator.free(value);
    state.method = try state.allocator.dupe(u8, req.method);
    state.url = try state.allocator.dupe(u8, req.url);
    state.body_copy = if (req.body) |body| try state.allocator.dupe(u8, body) else null;
    state.auth_header = if (req.headers) |headers| blk: {
        for (headers) |header| {
            if (std.mem.eql(u8, header[0], "Authorization")) break :blk try state.allocator.dupe(u8, header[1]);
        }
        break :blk null;
    } else null;
    state.content_type_header = if (req.headers) |headers| blk: {
        for (headers) |header| {
            if (std.mem.eql(u8, header[0], "Content-Type")) break :blk try state.allocator.dupe(u8, header[1]);
        }
        break :blk null;
    } else null;
    return .{ .status = state.status, .body = try allocator.dupe(u8, state.body) };
}

test "UnsealApiClient.init stores client and allocator" {
    const transport = struct {
        fn call(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
            _ = req;
            return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
        }
    }.call;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        transport,
    );
    defer client.deinit();

    const api = UnsealApiClient.init(std.testing.allocator, &client);
    try std.testing.expect(api.client == &client);
}

test "UnsealApiClient encodes agent room message endpoint and query" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"ok\":true}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const resp = try api.getAgentRoomMessages("agent/1", "!room:hs", "?from=s&limit=20");
    defer std.testing.allocator.free(resp);
    try std.testing.expectEqualStrings("GET", state.method.?);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/agents/agent%2F1/rooms/%21room%3Ahs/messages?from=s&limit=20", state.url.?);
    try std.testing.expectEqualStrings("Bearer tok", state.auth_header.?);
}

test "UnsealApiClient sends JSON body for mutable endpoints" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"id\":\"agent-1\"}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const resp = try api.createAgent("{\"name\":\"demo\"}");
    defer std.testing.allocator.free(resp);
    try std.testing.expectEqualStrings("POST", state.method.?);
    try std.testing.expectEqualStrings("application/json", state.content_type_header.?);
    try std.testing.expectEqualStrings("{\"name\":\"demo\"}", state.body_copy.?);
}

test "UnsealApiClient vault endpoints encode keys" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"value\":\"secret\"}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const resp = try api.patchVaultEntry("path/with space", "{\"value\":\"new\"}");
    defer std.testing.allocator.free(resp);
    try std.testing.expectEqualStrings("PATCH", state.method.?);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/vault/path%2Fwith%20space", state.url.?);
}

test "UnsealApiClient room endpoints cover info messages and working memory" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"room_id\":\"!room:hs\"}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const info_resp = try api.getRoomInfo("!room:hs");
    defer std.testing.allocator.free(info_resp);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/rooms/%21room%3Ahs/info", state.url.?);

    const wm_resp = try api.updateRoomWorkingMemory("!room:hs", "{\"memory\":\"x\"}");
    defer std.testing.allocator.free(wm_resp);
    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/rooms/%21room%3Ahs/working-memory", state.url.?);
}

test "UnsealApiClient schedule and storage endpoints post JSON" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"ok\":true}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const sched_resp = try api.updateScheduleStatus("sched/1", "{\"status\":\"paused\"}");
    defer std.testing.allocator.free(sched_resp);
    try std.testing.expectEqualStrings("POST", state.method.?);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/schedules/sched%2F1/status", state.url.?);

    const storage_resp = try api.getStoragePresignedUploadUrls("{\"files\":[]}");
    defer std.testing.allocator.free(storage_resp);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/storage/presigned-upload-urls", state.url.?);
}

test "UnsealApiClient stream endpoints use encoded ids" {
    var state = CaptureState{ .allocator = std.testing.allocator, .body = "{\"stream_id\":\"s1\"}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    const resp = try api.getWorkflowWebsocket("task/1");
    defer std.testing.allocator.free(resp);
    try std.testing.expectEqualStrings("GET", state.method.?);
    try std.testing.expectEqualStrings("https://hs.example/chatbot/v1/ws/workflow/task%2F1", state.url.?);
}

test "UnsealApiClient returns explicit error on non-2xx" {
    var state = CaptureState{ .allocator = std.testing.allocator, .status = 500, .body = "{\"err\":\"boom\"}" };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(std.testing.allocator, "https://hs.example", "tok", "DEVICE", captureTransport);
    defer client.deinit();
    var api = UnsealApiClient.init(std.testing.allocator, &client);

    try std.testing.expectError(error.UnsealApiRequestFailed, api.listAgents());
}

test "selectAgentUserId derives Matrix user_id from a flat agents array" {
    const json =
        \\[{"id":1,"bot_name":"noise","localpart":"noise","server_name":"hs.example","display_name":"Noise"},
        \\ {"id":2,"bot_name":"cloud-bot","localpart":"cloud-bot","server_name":"hs.example","display_name":"Cloud Agent"}]
    ;
    const user_id = try selectAgentUserId(std.testing.allocator, json, "Cloud Agent");
    defer std.testing.allocator.free(user_id);
    try std.testing.expectEqualStrings("@cloud-bot:hs.example", user_id);
}

test "selectAgentUserId handles nested agents wrapper with explicit selector" {
    const json =
        \\{"agents":[
        \\  {"id":9,"bot_name":"alpha","localpart":"alpha","server_name":"hs.example","display_name":"Alpha"},
        \\  {"id":10,"bot_name":"beta","localpart":"beta","server_name":"hs.example","display_name":"Beta"}
        \\]}
    ;
    const user_id = try selectAgentUserId(std.testing.allocator, json, "beta");
    defer std.testing.allocator.free(user_id);
    try std.testing.expectEqualStrings("@beta:hs.example", user_id);
}

test "selectAgentUserId returns AgentNotFound when selector misses" {
    const json =
        \\[{"id":1,"bot_name":"noise","localpart":"noise","server_name":"hs.example","display_name":"Noise"}]
    ;
    try std.testing.expectError(error.AgentNotFound, selectAgentUserId(std.testing.allocator, json, "Cloud Agent"));
}

test "selectAgentUserId accepts explicit Matrix user id fields" {
    const json =
        \\[{"display_name":"Cloud Agent","matrix_user_id":"@cloud-bot:hs.example"}]
    ;
    const user_id = try selectAgentUserId(std.testing.allocator, json, "Cloud Agent");
    defer std.testing.allocator.free(user_id);
    try std.testing.expectEqualStrings("@cloud-bot:hs.example", user_id);

    const json_camel =
        \\[{"display_name":"Cloud Agent","matrixUserId":"@cloud-bot:hs.example"}]
    ;
    const camel_user_id = try selectAgentUserId(std.testing.allocator, json_camel, "Cloud Agent");
    defer std.testing.allocator.free(camel_user_id);
    try std.testing.expectEqualStrings("@cloud-bot:hs.example", camel_user_id);
}
