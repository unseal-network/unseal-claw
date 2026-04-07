const std = @import("std");

const api_unseal_mod = @import("matrix/api_unseal.zig");
const client_mod = @import("matrix/client.zig");
const events_mod = @import("matrix/events.zig");
const store_mod = @import("matrix/store.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const olm_mod = @import("crypto/olm.zig");
const runtime_read_mod = @import("runtime/read.zig");
const runtime_send_mod = @import("runtime/send.zig");
const runtime_auth_mod = @import("runtime_auth.zig");
const unseal_setup = @import("setup.zig");

const log = std.log.scoped(.unseal_ops);

pub const Command = union(enum) {
    rooms,
    members: struct {
        room_id: []const u8,
    },
    history: struct {
        room_id: []const u8,
        limit: u32,
    },
    send_room: struct {
        room_id: []const u8,
        event_type: []const u8,
        content_json: []const u8,
    },
    send_to_device: struct {
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        event_type: []const u8,
        content_json: []const u8,
    },
    send_to_device_raw: struct {
        event_type: []const u8,
        txn_id: []const u8,
        messages_json: []const u8,
    },
    runtime_health,
    request_config: struct {
        selector: []const u8,
        reason: ?[]const u8,
    },
};

pub const ParsedCli = struct {
    command: Command,
};

pub const OpsClient = struct {
    matrix: *client_mod.MatrixClient,
    unseal_api: *api_unseal_mod.UnsealApiClient,
};

pub fn parseCli(args: []const []const u8) !ParsedCli {
    if (args.len == 0) return error.MissingCommand;

    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "rooms")) {
        if (args.len != 1) return error.InvalidArguments;
        return .{ .command = .rooms };
    }
    if (std.mem.eql(u8, cmd, "members")) {
        if (args.len != 2) return error.InvalidArguments;
        return .{ .command = .{ .members = .{ .room_id = args[1] } } };
    }
    if (std.mem.eql(u8, cmd, "history")) {
        if (args.len < 2 or args.len > 3) return error.InvalidArguments;
        const limit = if (args.len == 3) try std.fmt.parseInt(u32, args[2], 10) else 20;
        return .{ .command = .{ .history = .{ .room_id = args[1], .limit = limit } } };
    }
    if (std.mem.eql(u8, cmd, "send-room")) {
        if (args.len != 4) return error.InvalidArguments;
        return .{ .command = .{ .send_room = .{
            .room_id = args[1],
            .event_type = args[2],
            .content_json = args[3],
        } } };
    }
    if (std.mem.eql(u8, cmd, "send-to-device")) {
        if (args.len != 5) return error.InvalidArguments;
        return .{ .command = .{ .send_to_device = .{
            .target_user_id = args[1],
            .target_device_id = if (std.mem.eql(u8, args[2], "*")) null else args[2],
            .event_type = args[3],
            .content_json = args[4],
        } } };
    }
    if (std.mem.eql(u8, cmd, "send-to-device-raw")) {
        if (args.len != 4) return error.InvalidArguments;
        return .{ .command = .{ .send_to_device_raw = .{
            .event_type = args[1],
            .txn_id = args[2],
            .messages_json = args[3],
        } } };
    }
    if (std.mem.eql(u8, cmd, "runtime-health")) {
        if (args.len != 1) return error.InvalidArguments;
        return .{ .command = .runtime_health };
    }
    if (std.mem.eql(u8, cmd, "request-config")) {
        if (args.len < 2 or args.len > 3) return error.InvalidArguments;
        return .{ .command = .{ .request_config = .{
            .selector = args[1],
            .reason = if (args.len == 3) args[2] else null,
        } } };
    }

    return error.UnknownCommand;
}

fn writeJoinedRooms(writer: anytype, rooms: []const store_mod.RoomRow) !void {
    for (rooms) |room| {
        try writer.print("{s}", .{room.room_id});
        if (room.name) |value| try writer.print("\t{s}", .{value});
        if (room.encryption_algorithm) |value| try writer.print("\t{s}", .{value});
        try writer.writeByte('\n');
    }
}

fn writeRoomMembers(writer: anytype, rows: []const store_mod.RoomMemberRow) !void {
    for (rows) |row| {
        try writer.print("{s}\t{s}", .{ row.user_id, row.membership });
        if (row.display_name) |value| try writer.print("\t{s}", .{value});
        try writer.writeByte('\n');
    }
}

fn writeRoomHistory(writer: anytype, events: []const store_mod.StoredEvent) !void {
    for (events) |event| {
        const payload = event.decrypted_json orelse event.content_json;
        try writer.print("{d}\t{s}\t{s}\t{s}\n", .{
            event.origin_server_ts,
            event.event_id,
            event.sender,
            payload,
        });
    }
}

fn writeRuntimeHealth(writer: anytype, health: runtime_read_mod.MatrixRuntimeHealth) !void {
    const status = switch (health.state) {
        .unknown => "unknown",
        .healthy => "healthy",
        .degraded => "degraded",
    };
    try writer.print("status: {s}\n", .{status});
    if (health.last_sync_success_at) |value| {
        try writer.print("last_sync_success_at: {d}\n", .{value});
    }
    if (health.last_sync_failure_at) |value| {
        try writer.print("last_sync_failure_at: {d}\n", .{value});
    }
    if (health.failure_error_name) |value| {
        try writer.print("last_sync_failure_error_name: {s}\n", .{value});
    }
    if (health.failure_error_message) |value| {
        try writer.print("last_sync_failure_error_message: {s}\n", .{value});
    }
    try writer.print("consecutive_sync_failures: {d}\n", .{health.consecutive_sync_failures});
}

fn renderRuntimeHealthForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
) !void {
    var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    defer creds.deinit(allocator);

    var store = try openStoreForCredentials(allocator, creds_path, creds);
    defer store.close();

    const health = try runtime_read_mod.readMatrixRuntimeHealth(&store, allocator);
    defer health.deinit(allocator);
    try writeRuntimeHealth(writer, health);
}

pub fn requestConfigForSelectedAgent(
    allocator: std.mem.Allocator,
    client: OpsClient,
    selector: []const u8,
    reason: ?[]const u8,
    sender_user_id: []const u8,
    key_manager: *key_manager_mod.KeyManager,
) !void {
    try runtime_send_mod.requestConfigForSelectedAgent(
        allocator,
        client.unseal_api,
        key_manager,
        selector,
        reason,
        sender_user_id,
    );
}

pub fn sendEncryptedToMatrixTarget(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    key_manager: *key_manager_mod.KeyManager,
    target_user_id: []const u8,
    target_device_id: ?[]const u8,
    event_type: []const u8,
    content_json: []const u8,
) !void {
    try runtime_send_mod.sendEncryptedToDevice(
        allocator,
        key_manager,
        sender_user_id,
        target_user_id,
        target_device_id,
        event_type,
        content_json,
    );
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    var out = stdout;
    const err_writer = stderr;
    const parsed = parseCli(args) catch |parse_err| {
        try printUsage(err_writer);
        return parse_err;
    };

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    switch (parsed.command) {
        .rooms => {
            var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
            defer creds.deinit(allocator);

            var store = try openStoreForCredentials(allocator, creds_path, creds);
            defer store.close();

            const rooms = try runtime_read_mod.listJoinedRooms(&store, allocator);
            defer {
                for (rooms) |*room| room.deinit(allocator);
                allocator.free(rooms);
            }
            try writeJoinedRooms(out, rooms);
        },
        .members => |members| {
            var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
            defer creds.deinit(allocator);

            var store = try openStoreForCredentials(allocator, creds_path, creds);
            defer store.close();

            const rows = try runtime_read_mod.listRoomMembers(&store, allocator, members.room_id);
            defer {
                for (rows) |*row| row.deinit(allocator);
                allocator.free(rows);
            }
            try writeRoomMembers(out, rows);
        },
        .history => |history| {
            var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
            defer creds.deinit(allocator);

            var store = try openStoreForCredentials(allocator, creds_path, creds);
            defer store.close();

            const events = try runtime_read_mod.readRecentRoomHistory(&store, allocator, history.room_id, history.limit);
            defer {
                for (events) |*event| event.deinit(allocator);
                allocator.free(events);
            }
            try writeRoomHistory(out, events);
        },
        .runtime_health => {
            try renderRuntimeHealthForCredentialsPath(allocator, creds_path, out);
        },
        .send_room => |send_room| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path, ops_client.creds);
            defer store.close();
            var key_manager = try key_manager_mod.KeyManager.init(
                allocator,
                &store,
                &ops_client.matrix,
                ops_client.creds.device_id,
                extractServerName(ops_client.creds.user_id),
            );
            defer key_manager.deinit();
            try key_manager.loadFromStore();

            const event_id = try runtime_send_mod.sendRoomEvent(
                allocator,
                &key_manager,
                ops_client.creds.user_id,
                send_room.room_id,
                send_room.event_type,
                send_room.content_json,
            );
            defer allocator.free(event_id);

            try out.print("{s}\n", .{event_id});
        },
        .send_to_device => |send_to_device| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path, ops_client.creds);
            defer store.close();
            var key_manager = try key_manager_mod.KeyManager.init(
                allocator,
                &store,
                &ops_client.matrix,
                ops_client.creds.device_id,
                extractServerName(ops_client.creds.user_id),
            );
            defer key_manager.deinit();
            try key_manager.loadFromStore();

            try runtime_send_mod.sendEncryptedToDevice(
                allocator,
                &key_manager,
                ops_client.creds.user_id,
                send_to_device.target_user_id,
                send_to_device.target_device_id,
                send_to_device.event_type,
                send_to_device.content_json,
            );
            try out.writeAll("ok\n");
        },
        .send_to_device_raw => |send_to_device_raw| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);

            try runtime_send_mod.sendToDeviceRaw(
                &ops_client.matrix,
                send_to_device_raw.event_type,
                send_to_device_raw.txn_id,
                send_to_device_raw.messages_json,
            );
            try out.writeAll("ok\n");
        },
        .request_config => |request_config| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path, ops_client.creds);
            defer store.close();
            var key_manager = try key_manager_mod.KeyManager.init(
                allocator,
                &store,
                &ops_client.matrix,
                ops_client.creds.device_id,
                extractServerName(ops_client.creds.user_id),
            );
            defer key_manager.deinit();
            try key_manager.loadFromStore();

            var api = api_unseal_mod.UnsealApiClient.init(allocator, &ops_client.matrix);

            try runtime_send_mod.requestConfigForSelectedAgent(
                allocator,
                &api,
                &key_manager,
                request_config.selector,
                request_config.reason,
                ops_client.creds.user_id,
            );
            try out.writeAll("ok\n");
        },
    }
}

pub fn printUsage(writer: anytype) !void {
    var out = writer;
    try out.writeAll(
        \\Usage:
        \\  unseal ops rooms
        \\  unseal ops members <room-id>
        \\  unseal ops history <room-id> [limit]
        \\  unseal ops send-room <room-id> <event-type> <content-json>
        \\  unseal ops send-to-device <target-user-id> <target-device-id|*> <event-type> <content-json>
        \\  unseal ops send-to-device-raw <event-type> <txn-id> <messages-json>
        \\  unseal ops runtime-health
        \\  unseal ops request-config <agent-selector> [reason]
        \\
    );
}

const LoadedOpsClient = struct {
    creds: unseal_setup.Credentials,
    runtime_auth: ?*runtime_auth_mod.RuntimeAuth = null,
    matrix: client_mod.MatrixClient,

    fn deinit(self: *LoadedOpsClient, allocator: std.mem.Allocator) void {
        self.matrix.deinit();
        if (self.runtime_auth) |runtime_auth| {
            runtime_auth.deinit();
            allocator.destroy(runtime_auth);
        }
        self.creds.deinit(allocator);
    }
};

fn opsTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) anyerror!client_mod.HttpResponse {
    const response = try unseal_setup.stdTransport(allocator, .{
        .method = req.method,
        .url = req.url,
        .headers = req.headers,
        .body = req.body,
    });
    return .{
        .status = response.status,
        .body = response.body,
    };
}

fn loadOpsClient(allocator: std.mem.Allocator, creds_path: []const u8) !LoadedOpsClient {
    return loadOpsClientWithTransports(allocator, creds_path, opsTransport, unseal_setup.stdTransport);
}

fn loadOpsClientWithTransports(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    matrix_transport: client_mod.TransportFn,
    runtime_auth_transport: unseal_setup.TransportFn,
) !LoadedOpsClient {
    var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    errdefer creds.deinit(allocator);

    var client: LoadedOpsClient = undefined;
    client.creds = creds;
    client.runtime_auth = null;
    const maybe_runtime_auth = runtime_auth_mod.initForCredentials(
        allocator,
        client.creds,
        creds_path,
        runtime_auth_transport,
    ) catch |err| blk: {
        log.warn("ops runtime auth unavailable: {s}", .{@errorName(err)});
        break :blk null;
    };
    if (maybe_runtime_auth) |runtime_auth| {
        const runtime_auth_ptr = allocator.create(runtime_auth_mod.RuntimeAuth) catch |err| {
            var owned_runtime_auth = runtime_auth;
            owned_runtime_auth.deinit();
            return err;
        };
        runtime_auth_ptr.* = runtime_auth;
        client.runtime_auth = runtime_auth_ptr;
    }
    client.matrix = client_mod.MatrixClient.init(
        allocator,
        client.creds.homeserver,
        client.creds.access_token,
        client.creds.device_id,
        matrix_transport,
    );
    if (client.runtime_auth) |runtime_auth| {
        client.matrix.runtime_auth = runtime_auth;
    }
    return client;
}

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.MissingHome,
        else => return err,
    };
    defer allocator.free(home);
    return std.fs.path.join(allocator, &.{ home, ".config/nullclaw/credentials.json" });
}

fn openStoreForCredentials(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    creds: unseal_setup.Credentials,
) !store_mod.MatrixStore {
    const db_path = try unseal_setup.matrixDbPath(allocator, creds_path, creds);
    defer allocator.free(db_path);
    return store_mod.MatrixStore.open(allocator, db_path);
}

fn extractServerName(user_id: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, user_id, ':') orelse return user_id;
    if (colon + 1 >= user_id.len) return user_id;
    return user_id[colon + 1 ..];
}

test "parseCli parses history with explicit limit" {
    const parsed = try parseCli(&.{ "history", "!ops:hs", "5" });
    switch (parsed.command) {
        .history => |history| {
            try std.testing.expectEqualStrings("!ops:hs", history.room_id);
            try std.testing.expectEqual(@as(u32, 5), history.limit);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses targeted send-to-device and raw variant" {
    const targeted = try parseCli(&.{
        "send-to-device",
        "@cloud-bot:hs.example",
        "CLOUDDEV",
        events_mod.EVENT_A2D,
        "{\"msgtype\":\"context.request\",\"content\":{}}",
    });
    switch (targeted.command) {
        .send_to_device => |send_to_device| {
            try std.testing.expectEqualStrings("@cloud-bot:hs.example", send_to_device.target_user_id);
            try std.testing.expectEqualStrings("CLOUDDEV", send_to_device.target_device_id.?);
            try std.testing.expectEqualStrings(events_mod.EVENT_A2D, send_to_device.event_type);
            try std.testing.expectEqualStrings(
                "{\"msgtype\":\"context.request\",\"content\":{}}",
                send_to_device.content_json,
            );
        },
        else => return error.UnexpectedCommand,
    }

    const raw = try parseCli(&.{
        "send-to-device-raw",
        "m.room.encrypted",
        "txn-1",
        "{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"ciphertext\":{}}}}",
    });
    switch (raw.command) {
        .send_to_device_raw => |send_to_device_raw| {
            try std.testing.expectEqualStrings("m.room.encrypted", send_to_device_raw.event_type);
            try std.testing.expectEqualStrings("txn-1", send_to_device_raw.txn_id);
            try std.testing.expectEqualStrings(
                "{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"ciphertext\":{}}}}",
                send_to_device_raw.messages_json,
            );
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses request-config with optional reason" {
    const parsed = try parseCli(&.{ "request-config", "Cloud Agent", "initial" });
    switch (parsed.command) {
        .request_config => |request_config| {
            try std.testing.expectEqualStrings("Cloud Agent", request_config.selector);
            try std.testing.expectEqualStrings("initial", request_config.reason.?);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses runtime-health command" {
    const parsed = try parseCli(&.{"runtime-health"});
    switch (parsed.command) {
        .runtime_health => {},
        else => return error.UnexpectedCommand,
    }
}

// Regression: read commands must stay store-only and should not depend on the
// MatrixClient or sync daemon control flow.
test "ops read commands render persisted state through runtime read surface" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "matrix.db" });
    defer std.testing.allocator.free(db_path);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
    try store.upsertRoom("!beta:hs", null, null);
    try store.upsertRoomMember("!alpha:hs", "@alice:hs", "join", "Alice");
    try store.insertRoomEvent(
        "$ev1",
        "!alpha:hs",
        "@alice:hs",
        "m.room.message",
        "{\"body\":\"hello\"}",
        null,
        100,
    );

    const rooms = try runtime_read_mod.listJoinedRooms(&store, std.testing.allocator);
    defer {
        for (rooms) |*room| room.deinit(std.testing.allocator);
        std.testing.allocator.free(rooms);
    }

    const members = try runtime_read_mod.listRoomMembers(&store, std.testing.allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(std.testing.allocator);
        std.testing.allocator.free(members);
    }

    const events = try runtime_read_mod.readRecentRoomHistory(&store, std.testing.allocator, "!alpha:hs", 10);
    defer {
        for (events) |*event| event.deinit(std.testing.allocator);
        std.testing.allocator.free(events);
    }

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(std.testing.allocator);
    {
        const writer = buffer.writer(std.testing.allocator);
        try writeJoinedRooms(writer, rooms);
        try writeRoomMembers(writer, members);
        try writeRoomHistory(writer, events);
    }

    const expected =
        "!alpha:hs\tAlpha\tm.megolm.v1.aes-sha2\n" ++
        "!beta:hs\n" ++
        "@alice:hs\tjoin\tAlice\n" ++
        "100\t$ev1\t@alice:hs\t{\"body\":\"hello\"}\n";
    try std.testing.expectEqualStrings(expected, buffer.items);
}

test "ops runtime-health reads local store without Matrix client access" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEV1"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:hs.example"),
        .device_session_token = null,
    };
    defer creds.deinit(std.testing.allocator);
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const profile_db_path = try unseal_setup.matrixDbPath(std.testing.allocator, creds_path, creds);
    defer std.testing.allocator.free(profile_db_path);
    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, profile_db_path);
        defer store.close();
        try store.recordSyncSuccess();
    }

    const flat_db_path = try std.fs.path.join(std.testing.allocator, &.{ dir, "matrix.db" });
    defer std.testing.allocator.free(flat_db_path);
    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, flat_db_path);
        defer store.close();
        try store.recordSyncFailure("FlatDbError", "syncOnce: FlatDbError");
    }

    var stdout_buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buffer.deinit(std.testing.allocator);

    try renderRuntimeHealthForCredentialsPath(std.testing.allocator, creds_path, stdout_buffer.writer(std.testing.allocator));

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buffer.items, 1, "status: healthy"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buffer.items, 1, "last_sync_success_at:"));
    try std.testing.expect(!std.mem.containsAtLeast(u8, stdout_buffer.items, 1, "FlatDbError"));
}

test "ops runtime-health resolves a profile-scoped matrix db path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const base_creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEV1"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:hs.example"),
        .device_session_token = null,
    };
    defer base_creds.deinit(std.testing.allocator);

    const other_creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEV2"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:hs.example"),
        .device_session_token = null,
    };
    defer other_creds.deinit(std.testing.allocator);

    const db_path_one = try unseal_setup.matrixDbPath(std.testing.allocator, creds_path, base_creds);
    defer std.testing.allocator.free(db_path_one);
    const db_path_two = try unseal_setup.matrixDbPath(std.testing.allocator, creds_path, other_creds);
    defer std.testing.allocator.free(db_path_two);

    try std.testing.expect(!std.mem.eql(u8, db_path_one, db_path_two));
    try std.testing.expect(std.mem.startsWith(u8, db_path_one, dir));
    try std.testing.expect(std.mem.startsWith(u8, db_path_two, dir));
    try std.testing.expect(std.mem.indexOf(u8, db_path_one, "matrix-") != null);
    try std.testing.expect(std.mem.indexOf(u8, db_path_two, "matrix-") != null);
    try std.testing.expect(std.mem.endsWith(u8, db_path_one, ".db"));
    try std.testing.expect(std.mem.endsWith(u8, db_path_two, ".db"));
}

const CaptureState = struct {
    allocator: std.mem.Allocator,
    query_body: ?[]u8 = null,
    claim_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,
    send_url: ?[]u8 = null,
    send_body: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.query_body) |value| self.allocator.free(value);
        if (self.claim_body) |value| self.allocator.free(value);
        if (self.query_response_body) |value| self.allocator.free(value);
        if (self.claim_response_body) |value| self.allocator.free(value);
        if (self.send_url) |value| self.allocator.free(value);
        if (self.send_body) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = capture_state orelse return error.MissingCaptureState;

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"agents":[{"display_name":"Cloud Agent","localpart":"cloud-bot","server_name":"hs.example"},{"display_name":"Other Agent","localpart":"other-bot","server_name":"hs.example"}]}
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        if (state.query_body) |value| allocator.free(value);
        state.query_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        const response_body = state.query_response_body orelse return error.MissingQueryResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
        if (state.claim_body) |value| allocator.free(value);
        state.claim_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        const response_body = state.claim_response_body orelse return error.MissingClaimResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/m.room.encrypted/") != null) {
        if (state.send_url) |value| allocator.free(value);
        if (state.send_body) |value| allocator.free(value);
        state.send_url = try allocator.dupe(u8, req.url);
        state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return error.UnexpectedRequest;
}

test "requestConfigForSelectedAgent targets selected Matrix user id" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var matrix = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var remote_account = try olm_mod.OlmAccount.init(std.testing.allocator);
    defer remote_account.deinit(std.testing.allocator);
    try remote_account.generateOneTimeKeys(std.testing.allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(std.testing.allocator);
    {
        const writer = query_response.writer(std.testing.allocator);
        try writer.writeAll("{\"device_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"user_id\":\"@cloud-bot:hs.example\",\"device_id\":\"CLOUDDEV\",\"keys\":{\"curve25519:CLOUDDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:CLOUDDEV\":\"sign-cloud\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(std.testing.allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(std.testing.allocator);
    {
        const writer = claim_response.writer(std.testing.allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(std.testing.allocator);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        std.testing.allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    var api = api_unseal_mod.UnsealApiClient.init(std.testing.allocator, &matrix);

    try requestConfigForSelectedAgent(std.testing.allocator, .{
        .matrix = &matrix,
        .unseal_api = &api,
    }, "Cloud Agent", "initial", "@local:hs.example", &key_manager);

    try std.testing.expect(std.mem.indexOf(u8, state.query_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.claim_body.?, "\"CLOUDDEV\":\"signed_curve25519\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/m.room.encrypted/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "m.room.encrypted") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"ciphertext\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"context.request\"") == null);
}

test "sendEncryptedToMatrixTarget targets selected matrix user and device" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var matrix = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var remote_account = try olm_mod.OlmAccount.init(std.testing.allocator);
    defer remote_account.deinit(std.testing.allocator);
    try remote_account.generateOneTimeKeys(std.testing.allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(std.testing.allocator);
    {
        const writer = query_response.writer(std.testing.allocator);
        try writer.writeAll("{\"device_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"user_id\":\"@cloud-bot:hs.example\",\"device_id\":\"CLOUDDEV\",\"keys\":{\"curve25519:CLOUDDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:CLOUDDEV\":\"sign-cloud\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(std.testing.allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(std.testing.allocator);
    {
        const writer = claim_response.writer(std.testing.allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(std.testing.allocator);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        std.testing.allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    try sendEncryptedToMatrixTarget(
        std.testing.allocator,
        "@local:hs.example",
        &key_manager,
        "@cloud-bot:hs.example",
        "CLOUDDEV",
        events_mod.EVENT_A2D,
        "{\"msgtype\":\"context.request\",\"content\":{\"reason\":\"manual\"}}",
    );

    try std.testing.expect(std.mem.indexOf(u8, state.query_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.claim_body.?, "\"CLOUDDEV\":\"signed_curve25519\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/m.room.encrypted/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"CLOUDDEV\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"ciphertext\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"manual\"") == null);
}

test "loadOpsClientWithTransports wires runtime auth onto Matrix client" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const creds_path = try std.fs.path.join(allocator, &.{ root, "credentials.json" });
    defer allocator.free(creds_path);

    const homeserver = try allocator.dupe(u8, "https://api.example.com");
    defer allocator.free(homeserver);
    const access_token = try allocator.dupe(u8, "old_tok");
    defer allocator.free(access_token);
    const device_id = try allocator.dupe(u8, "DEV123");
    defer allocator.free(device_id);
    const user_id = try allocator.dupe(u8, "@alice:example.com");
    defer allocator.free(user_id);
    const device_session_token = try allocator.dupe(u8, "dst_123");
    defer allocator.free(device_session_token);

    try unseal_setup.saveCredentials(allocator, creds_path, .{
        .homeserver = homeserver,
        .access_token = access_token,
        .device_id = device_id,
        .user_id = user_id,
        .device_session_token = device_session_token,
    });

    var client = try loadOpsClientWithTransports(
        allocator,
        creds_path,
        captureTransport,
        opsRuntimeAuthTransport,
    );
    defer client.deinit(allocator);

    try std.testing.expect(client.runtime_auth != null);
    try std.testing.expect(client.matrix.runtime_auth != null);
    try std.testing.expect(client.matrix.runtime_auth.? == client.runtime_auth.?);

    const token = try client.matrix.runtime_auth.?.currentAccessToken();
    defer allocator.free(token);
    try std.testing.expectEqualStrings("old_tok", token);
}

fn opsRuntimeAuthTransport(allocator: std.mem.Allocator, req: unseal_setup.HttpRequest) anyerror!unseal_setup.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "auth_metadata") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://auth.example.com/",
                \\"device_authorization_endpoint":"https://auth.example.com/device_authorization",
                \\"token_endpoint":"https://auth.example.com/token",
                \\"registration_endpoint":"https://auth.example.com/oauth2/registration"}
            ),
        };
    }

    return error.UnexpectedRequest;
}
