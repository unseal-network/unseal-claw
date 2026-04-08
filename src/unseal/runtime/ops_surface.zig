const builtin = @import("builtin");
const std = @import("std");

const ops_models_mod = @import("ops_models.zig");
const ops_render_mod = @import("ops_render.zig");
const runtime_read_mod = @import("read.zig");
const c = @cImport({
    @cInclude("stdlib.h");
});

const store_mod = if (builtin.is_test) struct {} else @import("../matrix/store.zig");

pub const Command = union(enum) {
    rooms,
    sync_status,
    members: struct {
        room_id: []const u8,
    },
    history: struct {
        room_id: []const u8,
        limit: u32,
    },
    runtime_health,
    runtime_readiness,
    runtime_status,
};

pub const ParsedCli = struct {
    command: Command,
    output_mode: ops_render_mod.OutputMode = .text,
};

const LoadedCredentials = struct {
    homeserver: []u8,
    user_id: []u8,
    device_id: []u8,

    fn deinit(self: *LoadedCredentials, allocator: std.mem.Allocator) void {
        allocator.free(self.homeserver);
        allocator.free(self.user_id);
        allocator.free(self.device_id);
    }
};

const TestSyncHealthSnapshot = struct {
    last_success_at: ?i64,
    last_failure_at: ?i64,
    failure_error_name: ?[]u8,
    failure_error_message: ?[]u8,
    consecutive_failures: u32,

    pub fn deinit(self: *TestSyncHealthSnapshot, allocator: std.mem.Allocator) void {
        if (self.failure_error_name) |value| allocator.free(value);
        if (self.failure_error_message) |value| allocator.free(value);
    }
};

fn encodePathComponentHex(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    const encoded = try allocator.alloc(u8, value.len * 2);
    errdefer allocator.free(encoded);

    const digits = "0123456789abcdef";
    for (value, 0..) |ch, i| {
        encoded[i * 2] = digits[ch >> 4];
        encoded[i * 2 + 1] = digits[ch & 0x0f];
    }

    return encoded;
}

fn loadCredentialsLite(allocator: std.mem.Allocator, path: []const u8) !LoadedCredentials {
    const json = std.fs.cwd().readFileAlloc(allocator, path, 64 * 1024) catch |err| {
        if (err == error.FileNotFound) return error.MissingCredentials;
        return err;
    };
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return error.InvalidCredentials,
    };

    const homeserver = (obj.get("homeserver") orelse return error.MissingHomeserver).string;
    const user_id = (obj.get("user_id") orelse return error.MissingUserId).string;
    const device_id = (obj.get("device_id") orelse return error.MissingDeviceId).string;

    return .{
        .homeserver = try allocator.dupe(u8, homeserver),
        .user_id = try allocator.dupe(u8, user_id),
        .device_id = try allocator.dupe(u8, device_id),
    };
}

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.MissingHome,
        else => return err,
    };
    defer allocator.free(home);
    return std.fs.path.join(allocator, &.{ home, ".config/nullclaw/credentials.json" });
}

fn matrixDbPath(allocator: std.mem.Allocator, creds_path: []const u8, creds: LoadedCredentials) ![]u8 {
    const dir = std.fs.path.dirname(creds_path) orelse ".";

    const homeserver_component = try encodePathComponentHex(allocator, creds.homeserver);
    defer allocator.free(homeserver_component);
    const user_id_component = try encodePathComponentHex(allocator, creds.user_id);
    defer allocator.free(user_id_component);
    const device_id_component = try encodePathComponentHex(allocator, creds.device_id);
    defer allocator.free(device_id_component);

    const profile_dir = try std.fs.path.join(
        allocator,
        &.{ dir, "matrix", homeserver_component, user_id_component, device_id_component },
    );
    defer allocator.free(profile_dir);

    return std.fs.path.join(allocator, &.{ profile_dir, "matrix.db" });
}

fn openStoreForCredentials(allocator: std.mem.Allocator, creds_path: []const u8) !if (builtin.is_test) TestStore else store_mod.MatrixStore {
    const creds = try loadCredentialsLite(allocator, creds_path);
    defer {
        var owned = creds;
        owned.deinit(allocator);
    }

    const db_path = try matrixDbPath(allocator, creds_path, creds);
    defer allocator.free(db_path);

    if (std.fs.path.dirname(db_path)) |dir| {
        try std.fs.cwd().makePath(dir);
    }

    if (builtin.is_test) {
        return test_store_fixture orelse error.MissingTestStoreFixture;
    } else {
        return try store_mod.MatrixStore.open(allocator, db_path);
    }
}

pub fn parseCli(args: []const []const u8) !ParsedCli {
    if (args.len == 0) return error.MissingCommand;

    var trimmed_args = args;
    var output_mode = ops_render_mod.OutputMode.text;
    if (std.mem.eql(u8, args[args.len - 1], "--json")) {
        trimmed_args = args[0 .. args.len - 1];
        output_mode = .json;
    }

    if (trimmed_args.len == 0) return error.InvalidArguments;

    const cmd = trimmed_args[0];
    if (std.mem.eql(u8, cmd, "rooms")) {
        if (trimmed_args.len != 1) return error.InvalidArguments;
        return .{ .command = .rooms, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "sync-status")) {
        if (trimmed_args.len != 1) return error.InvalidArguments;
        return .{ .command = .sync_status, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "members")) {
        if (trimmed_args.len != 2) return error.InvalidArguments;
        return .{ .command = .{ .members = .{ .room_id = trimmed_args[1] } }, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "history")) {
        if (trimmed_args.len < 2 or trimmed_args.len > 3) return error.InvalidArguments;
        const limit = if (trimmed_args.len == 3) try std.fmt.parseInt(u32, trimmed_args[2], 10) else 20;
        return .{ .command = .{ .history = .{ .room_id = trimmed_args[1], .limit = limit } }, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-health")) {
        if (trimmed_args.len != 1) return error.InvalidArguments;
        return .{ .command = .runtime_health, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-readiness")) {
        if (trimmed_args.len != 1) return error.InvalidArguments;
        return .{ .command = .runtime_readiness, .output_mode = output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-status")) {
        if (trimmed_args.len != 1) return error.InvalidArguments;
        return .{ .command = .runtime_status, .output_mode = output_mode };
    }

    return error.UnknownCommand;
}

fn renderCommandForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    parsed: ParsedCli,
    writer: anytype,
) !void {
    switch (parsed.command) {
        .rooms => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const rooms = try runtime_read_mod.listJoinedRooms(&store, allocator);
            defer {
                for (rooms) |*room| room.deinit(allocator);
                allocator.free(rooms);
            }
            try ops_render_mod.renderRooms(writer, allocator, rooms, parsed.output_mode);
        },
        .sync_status => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const status = try runtime_read_mod.readSyncStatus(&store, allocator, std.time.milliTimestamp());
            defer status.deinit(allocator);
            try ops_render_mod.renderSyncStatus(writer, allocator, status, parsed.output_mode);
        },
        .members => |members| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const rows = try runtime_read_mod.listRoomMembers(&store, allocator, members.room_id);
            defer {
                for (rows) |*row| row.deinit(allocator);
                allocator.free(rows);
            }
            try ops_render_mod.renderMembers(writer, allocator, rows, parsed.output_mode);
        },
        .history => |history| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const events = try runtime_read_mod.readRecentRoomHistory(&store, allocator, history.room_id, history.limit);
            defer {
                for (events) |*event| event.deinit(allocator);
                allocator.free(events);
            }
            try ops_render_mod.renderHistory(writer, allocator, events, parsed.output_mode);
        },
        .runtime_health => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const health = try runtime_read_mod.readMatrixRuntimeHealth(&store, allocator);
            defer health.deinit(allocator);
            try ops_render_mod.renderRuntimeHealth(writer, allocator, health, parsed.output_mode);
        },
        .runtime_readiness => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const readiness = try runtime_read_mod.readMatrixRuntimeReadiness(&store, allocator);
            defer readiness.deinit(allocator);
            try ops_render_mod.renderRuntimeReadiness(writer, allocator, readiness, parsed.output_mode);
        },
        .runtime_status => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const status = try runtime_read_mod.readRuntimeStatus(&store, allocator);
            defer status.deinit(allocator);
            try ops_render_mod.renderRuntimeStatus(writer, allocator, status, parsed.output_mode);
        },
    }
}

pub fn runParsed(allocator: std.mem.Allocator, parsed: ParsedCli, stdout: anytype) !void {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    try renderCommandForCredentialsPath(allocator, creds_path, parsed, stdout);
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    const parsed = parseCli(args) catch |err| {
        if (err != error.UnknownCommand) {
            try printUsage(stderr);
        }
        return err;
    };
    try runParsed(allocator, parsed, stdout);
}

pub fn printUsage(writer: anytype) !void {
    var out = writer;
    try out.writeAll(
        \\Usage:
        \\  unseal ops rooms [--json]
        \\  unseal ops sync-status [--json]
        \\  unseal ops members <room-id> [--json]
        \\  unseal ops history <room-id> [limit] [--json]
        \\  unseal ops runtime-health [--json]
        \\  unseal ops runtime-readiness [--json]
        \\  unseal ops runtime-status [--json]
        \\
    );
}

const TestStore = struct {
    sync_token: ?[]u8 = null,
    last_successful_sync_at_ms: ?i64 = null,
    health: TestSyncHealthSnapshot = .{
        .last_success_at = null,
        .last_failure_at = null,
        .failure_error_name = null,
        .failure_error_message = null,
        .consecutive_failures = 0,
    },

    rooms: []ops_models_mod.RoomSummary = &.{},
    members: []ops_models_mod.MemberSummary = &.{},
    events: []ops_models_mod.HistoryEvent = &.{},

    fn deinit(self: *TestStore, allocator: std.mem.Allocator) void {
        if (self.sync_token) |value| allocator.free(value);
        self.health.deinit(allocator);
        for (self.rooms) |*room| room.deinit(allocator);
        allocator.free(self.rooms);
        for (self.members) |*member| member.deinit(allocator);
        allocator.free(self.members);
        for (self.events) |*event| event.deinit(allocator);
        allocator.free(self.events);
    }

    pub fn close(self: *TestStore) void {
        _ = self;
    }

    pub fn getSyncStatus(self: *TestStore, allocator: std.mem.Allocator) !ops_models_mod.SyncStatus {
        return .{
            .sync_token = if (self.sync_token) |token| try allocator.dupe(u8, token) else null,
            .last_successful_sync_at_ms = self.last_successful_sync_at_ms,
            .freshness_age_ms = if (self.last_successful_sync_at_ms) |value| std.time.milliTimestamp() - value else null,
        };
    }

    pub fn loadSyncHealth(self: *TestStore, allocator: std.mem.Allocator) !TestSyncHealthSnapshot {
        return .{
            .last_success_at = self.health.last_success_at,
            .last_failure_at = self.health.last_failure_at,
            .consecutive_failures = self.health.consecutive_failures,
            .failure_error_name = if (self.health.failure_error_name) |value| try allocator.dupe(u8, value) else null,
            .failure_error_message = if (self.health.failure_error_message) |value| try allocator.dupe(u8, value) else null,
        };
    }

    pub fn getRooms(self: *TestStore, allocator: std.mem.Allocator) ![]ops_models_mod.RoomSummary {
        return try cloneRooms(allocator, self.rooms);
    }

    pub fn getRoomMembers(self: *TestStore, allocator: std.mem.Allocator, room_id: []const u8) ![]ops_models_mod.MemberSummary {
        _ = room_id;
        return try cloneMembers(allocator, self.members);
    }

    pub fn getRecentRoomEvents(self: *TestStore, allocator: std.mem.Allocator, room_id: []const u8, limit: u32) ![]ops_models_mod.HistoryEvent {
        _ = room_id;
        const capped = @min(self.events.len, limit);
        return try cloneEvents(allocator, self.events[0..capped]);
    }
};

var test_store_fixture: ?TestStore = null;

fn cloneRooms(allocator: std.mem.Allocator, rooms: []const ops_models_mod.RoomSummary) ![]ops_models_mod.RoomSummary {
    var list: std.ArrayListUnmanaged(ops_models_mod.RoomSummary) = .empty;
    errdefer {
        for (list.items) |*room| room.deinit(allocator);
        list.deinit(allocator);
    }
    for (rooms) |room| {
        try list.append(allocator, try ops_models_mod.buildRoomSummary(allocator, .{
            .room_id = room.room_id,
            .name = room.name,
            .encryption_algorithm = room.encryption_algorithm,
        }));
    }
    return try list.toOwnedSlice(allocator);
}

fn cloneMembers(allocator: std.mem.Allocator, members: []const ops_models_mod.MemberSummary) ![]ops_models_mod.MemberSummary {
    var list: std.ArrayListUnmanaged(ops_models_mod.MemberSummary) = .empty;
    errdefer {
        for (list.items) |*member| member.deinit(allocator);
        list.deinit(allocator);
    }
    for (members) |member| {
        try list.append(allocator, try ops_models_mod.buildMemberSummary(allocator, .{
            .user_id = member.user_id,
            .membership = member.membership,
            .display_name = member.display_name,
        }));
    }
    return try list.toOwnedSlice(allocator);
}

fn cloneEvents(allocator: std.mem.Allocator, events: []const ops_models_mod.HistoryEvent) ![]ops_models_mod.HistoryEvent {
    var list: std.ArrayListUnmanaged(ops_models_mod.HistoryEvent) = .empty;
    errdefer {
        for (list.items) |*event| event.deinit(allocator);
        list.deinit(allocator);
    }
    for (events) |event| {
        try list.append(allocator, try ops_models_mod.buildHistoryEvent(allocator, .{
            .event_id = event.event_id,
            .sender = event.sender,
            .event_type = event.event_type,
            .content_json = event.content_json,
            .decrypted_json = event.decrypted_json,
            .body = event.body,
            .msgtype = event.msgtype,
            .origin_server_ts = event.origin_server_ts,
        }));
    }
    return try list.toOwnedSlice(allocator);
}

test "ops read surface parses json output mode for runtime-status" {
    const parsed = try parseCli(&.{ "runtime-status", "--json" });
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, parsed.output_mode);
    switch (parsed.command) {
        .runtime_status => {},
        else => return error.UnexpectedCommand,
    }
}

test "ops read surface prefers decrypted history body in text output" {
    const allocator = std.testing.allocator;
    const event = try ops_models_mod.buildHistoryEvent(allocator, .{
        .event_id = "$ev1",
        .sender = "@alice:hs",
        .event_type = "m.room.message",
        .content_json = "{\"body\":\"raw\"}",
        .decrypted_json = "{\"body\":\"hello\",\"msgtype\":\"m.text\"}",
        .body = "hello",
        .msgtype = "m.text",
        .origin_server_ts = 123,
    });
    defer event.deinit(allocator);

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(allocator);
    const writer = buffer.writer(allocator);
    try ops_render_mod.renderHistory(writer, allocator, &.{event}, .text);

    try std.testing.expect(std.mem.indexOf(u8, buffer.items, "hello") != null);
    try std.testing.expect(std.mem.indexOf(u8, buffer.items, "{\"body\":\"hello\"}") == null);
}

test "ops read surface runtime-status command renders json" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);

    const home_dir = try std.fs.path.join(allocator, &.{ root, "home" });
    defer allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "nullclaw" });
    defer allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ config_dir, "credentials.json" });
    defer allocator.free(creds_path);
    {
        const file = try std.fs.cwd().createFile(creds_path, .{});
        defer file.close();
        try file.writeAll("{\"homeserver\":\"https://example.com\",\"user_id\":\"@alice:hs\",\"device_id\":\"DEVICE\"}");
    }

    const previous_home = std.process.getEnvVarOwned(allocator, "HOME") catch null;
    defer if (previous_home) |value| allocator.free(value);
    const previous_home_z = if (previous_home) |value| try allocator.dupeZ(u8, value) else null;
    defer if (previous_home_z) |value| allocator.free(value);
    const home_dir_z = try allocator.dupeZ(u8, home_dir);
    defer allocator.free(home_dir_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_dir_z.ptr, 1));
    defer if (previous_home_z) |value| {
        _ = c.setenv("HOME", value.ptr, 1);
    } else {
        _ = c.unsetenv("HOME");
    };

    const sync_token = try allocator.dupe(u8, "s-runtime");
    const failure_error_name = try allocator.dupe(u8, "TestError");
    const failure_error_message = try allocator.dupe(u8, "syncOnce: TestError");
    const now_ms = std.time.milliTimestamp();
    test_store_fixture = .{
        .sync_token = sync_token,
        .last_successful_sync_at_ms = now_ms,
        .health = .{
            .last_success_at = now_ms,
            .last_failure_at = null,
            .consecutive_failures = 0,
            .failure_error_name = failure_error_name,
            .failure_error_message = failure_error_message,
        },
        .rooms = &.{},
        .members = &.{},
        .events = &.{},
    };
    defer {
        if (test_store_fixture) |*store| {
            store.deinit(allocator);
            test_store_fixture = null;
        }
    }

    const parsed = try parseCli(&.{ "runtime-status", "--json" });
    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(allocator);
    try runParsed(allocator, parsed, buffer.writer(allocator));

    const trimmed = std.mem.trim(u8, buffer.items, "\r\n\t ");
    const parsed_json = try std.json.parseFromSlice(std.json.Value, allocator, trimmed, .{});
    defer parsed_json.deinit();
    const root_obj = parsed_json.value.object;
    try std.testing.expect(root_obj.get("sync_status") != null);
    try std.testing.expect(root_obj.get("readiness") != null);
}
