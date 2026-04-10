const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

pub const DownloadRequest = struct {
    agent_id: []const u8,
    object_keys: []const []const u8,
};

pub const DownloadedObject = struct {
    key: []u8,
    body: []u8,

    pub fn deinit(self: *DownloadedObject, allocator: std.mem.Allocator) void {
        allocator.free(self.key);
        allocator.free(self.body);
        self.* = undefined;
    }
};

pub const StorageFetchFn = *const fn (
    fetch_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    sts_token: *const skill_client_mod.StorageStsTokenResponse,
    key: []const u8,
) anyerror!DownloadedObject;

pub const CloudSkillStorage = struct {
    allocator: std.mem.Allocator,
    client: ?*skill_client_mod.SkillClient,
    fetch_ctx: ?*anyopaque,
    fetch_fn: StorageFetchFn,

    pub fn init(
        allocator: std.mem.Allocator,
        client: ?*skill_client_mod.SkillClient,
        fetch_ctx: ?*anyopaque,
        fetch_fn: StorageFetchFn,
    ) CloudSkillStorage {
        return .{
            .allocator = allocator,
            .client = client,
            .fetch_ctx = fetch_ctx,
            .fetch_fn = fetch_fn,
        };
    }

    pub fn fetchObjects(self: *CloudSkillStorage, request: DownloadRequest) ![]DownloadedObject {
        if (request.object_keys.len == 0) return error.MissingCloudSkillObjectKeys;
        for (request.object_keys) |key| {
            if (key.len == 0) return error.EmptyCloudSkillObjectKey;
        }

        const client = self.client orelse return error.MissingCloudSkillClient;

        var sts_token = try client.getStorageStsToken(.{
            .scope = "agent",
            .agent_id = request.agent_id,
            .actions = &.{"get-object"},
        });
        defer sts_token.deinit(self.allocator);

        var objects = try self.allocator.alloc(DownloadedObject, request.object_keys.len);
        var initialized: usize = 0;
        errdefer {
            for (objects[0..initialized]) |*object| object.deinit(self.allocator);
            self.allocator.free(objects);
        }

        for (request.object_keys) |key| {
            objects[initialized] = try self.fetch_fn(self.fetch_ctx, self.allocator, &sts_token, key);
            initialized += 1;
        }

        return objects;
    }
};

const TransportState = struct {
    allocator: std.mem.Allocator,
    events: std.ArrayListUnmanaged([]u8) = .empty,
    body_copy: ?[]u8 = null,

    fn deinit(self: *TransportState) void {
        for (self.events.items) |event| self.allocator.free(event);
        self.events.deinit(self.allocator);
        if (self.body_copy) |body| self.allocator.free(body);
    }

    fn record(self: *TransportState, event: []const u8) !void {
        try self.events.append(self.allocator, try self.allocator.dupe(u8, event));
    }
};

var transport_state: ?*TransportState = null;

fn captureTransport(_: *anyopaque, allocator: std.mem.Allocator, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
    _ = method;
    _ = path;

    const state = transport_state orelse return error.MissingTransportState;
    if (state.body_copy) |body| state.allocator.free(body);
    state.body_copy = if (body_json) |body| try state.allocator.dupe(u8, body) else null;
    try state.record("sts");

    return try allocator.dupe(u8,
        \\{"credentials":{"accessKeyId":"AKIA","secretAccessKey":"SECRET","sessionToken":"TOKEN","expiration":"2026-04-07T13:00:00Z"},"minioMode":false,"s3Config":{"endpoint":"https://s3.example.com","region":"us-east-1","bucket":"agents","prefix":"agents/agent-a/"}}
    );
}

fn recordFetchEvent(allocator: std.mem.Allocator, key: []const u8) !void {
    const state = transport_state orelse return error.MissingTransportState;

    var event = std.ArrayListUnmanaged(u8){};
    defer event.deinit(allocator);
    const writer = event.writer(allocator);
    try writer.print("fetch:{s}", .{key});
    try state.record(event.items);
}

fn fetchObject(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    _: *const skill_client_mod.StorageStsTokenResponse,
    key: []const u8,
) !DownloadedObject {
    try recordFetchEvent(allocator, key);
    return .{
        .key = try allocator.dupe(u8, key),
        .body = try allocator.dupe(u8, "downloaded-body"),
    };
}

test "CloudSkillStorage requests sts token before downloading skill objects" {
    const testing = std.testing;

    var state = TransportState{ .allocator = testing.allocator };
    defer state.deinit();
    transport_state = &state;
    defer transport_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var storage = CloudSkillStorage.init(testing.allocator, &client, null, fetchObject);

    const keys = [_][]const u8{
        "skills/cloud-docs/SKILL.md",
        "skills/cloud-docs/assets/guide.md",
    };
    const downloaded = try storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = keys[0..],
    });
    defer {
        for (downloaded) |*object| object.deinit(testing.allocator);
        testing.allocator.free(downloaded);
    }

    try testing.expectEqual(@as(usize, 3), state.events.items.len);
    try testing.expectEqualStrings("sts", state.events.items[0]);
    try testing.expectEqualStrings("fetch:skills/cloud-docs/SKILL.md", state.events.items[1]);
    try testing.expectEqualStrings("fetch:skills/cloud-docs/assets/guide.md", state.events.items[2]);
    try testing.expectEqualStrings("{\"scope\":\"agent\",\"agentId\":\"@agent:hs\",\"actions\":[\"get-object\"]}", state.body_copy.?);
}

test "CloudSkillStorage rejects empty object list" {
    const testing = std.testing;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var storage = CloudSkillStorage.init(testing.allocator, &client, null, fetchObject);

    try testing.expectError(error.MissingCloudSkillObjectKeys, storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = &.{},
    }));
}

test "CloudSkillStorage rejects empty individual object keys before sts request" {
    const testing = std.testing;

    var state = TransportState{ .allocator = testing.allocator };
    defer state.deinit();
    transport_state = &state;
    defer transport_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var storage = CloudSkillStorage.init(testing.allocator, &client, null, fetchObject);

    try testing.expectError(error.EmptyCloudSkillObjectKey, storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = &.{ "skills/cloud-docs/SKILL.md", "" },
    }));
    try testing.expectEqual(@as(usize, 0), state.events.items.len);
    try testing.expect(state.body_copy == null);
}

test "CloudSkillStorage requires attached skill client" {
    const testing = std.testing;

    var storage = CloudSkillStorage.init(testing.allocator, null, null, fetchObject);

    try testing.expectError(error.MissingCloudSkillClient, storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = &.{"skills/cloud-docs/SKILL.md"},
    }));
}
