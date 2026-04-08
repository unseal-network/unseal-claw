const std = @import("std");
const build_options = @import("build_options");
const c = @cImport({
    @cInclude("stdlib.h");
});

const api_unseal_mod = @import("matrix/api_unseal.zig");
const client_mod = @import("matrix/client.zig");
const events_mod = @import("matrix/events.zig");
const store_mod = @import("matrix/store.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const olm_mod = @import("crypto/olm.zig");
const ops_models_mod = @import("runtime/ops_models.zig");
const runtime_read_mod = @import("runtime/read.zig");
const ops_render_mod = @import("runtime/ops_render.zig");
const ops_surface_mod = @import("runtime/ops_surface.zig");
const runtime_send_mod = @import("runtime/send.zig");
const unseal_setup = @import("setup.zig");

pub const Command = union(enum) {
    rooms,
    sync_status,
    runtime_status,
    members: struct {
        room_id: []const u8,
    },
    history: struct {
        room_id: []const u8,
        limit: u32,
    },
    send: struct {
        room_id: []const u8,
        message: []const u8,
        mentions: std.ArrayListUnmanaged([]const u8),
        reply_to: ?[]const u8,
    },
    chat: struct {
        user_id: []const u8,
        message: []const u8,
        mentions: std.ArrayListUnmanaged([]const u8),
        reply_to: ?[]const u8,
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
    runtime_readiness,
    request_config: struct {
        selector: []const u8,
        reason: ?[]const u8,
    },
};

pub const ParsedCli = struct {
    command: Command,
    output_mode: ops_render_mod.OutputMode = .text,

    fn deinit(self: *ParsedCli, allocator: std.mem.Allocator) void {
        switch (self.command) {
            .send => |*send| send.mentions.deinit(allocator),
            .chat => |*chat| chat.mentions.deinit(allocator),
            else => {},
        }
    }
};

pub const OpsClient = struct {
    matrix: *client_mod.MatrixClient,
    unseal_api: *api_unseal_mod.UnsealApiClient,
};

pub fn parseCli(allocator: std.mem.Allocator, args: []const []const u8) !ParsedCli {
    if (args.len == 0) return error.MissingCommand;

    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "rooms")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .rooms, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "sync-status")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .sync_status, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-status")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .runtime_status, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "send")) {
        return parseSendCli(allocator, args[1..]);
    }
    if (std.mem.eql(u8, cmd, "chat")) {
        return parseChatCli(allocator, args[1..]);
    }
    if (std.mem.eql(u8, cmd, "members")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 1) return error.InvalidArguments;
        return .{ .command = .{ .members = .{ .room_id = parsed.args[0] } }, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "history")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len < 1 or parsed.args.len > 2) return error.InvalidArguments;
        const limit = if (parsed.args.len == 2) try std.fmt.parseInt(u32, parsed.args[1], 10) else 20;
        return .{ .command = .{ .history = .{ .room_id = parsed.args[0], .limit = limit } }, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "send-room-raw") or std.mem.eql(u8, cmd, "send-room")) {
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
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .runtime_health, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-readiness")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .runtime_readiness, .output_mode = parsed.output_mode };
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

fn parseSendCli(allocator: std.mem.Allocator, args: []const []const u8) !ParsedCli {
    const parsed_args = parseOutputModeArgs(args);
    var room_id: ?[]const u8 = null;
    var message: ?[]const u8 = null;
    var reply_to: ?[]const u8 = null;
    var mentions: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer mentions.deinit(allocator);

    var i: usize = 0;
    while (i < parsed_args.args.len) {
        const flag = parsed_args.args[i];
        i += 1;

        if (std.mem.eql(u8, flag, "--room")) {
            if (room_id != null or i >= parsed_args.args.len) return error.InvalidArguments;
            room_id = parsed_args.args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--message")) {
            if (message != null or i >= parsed_args.args.len) return error.InvalidArguments;
            message = parsed_args.args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--mention")) {
            if (i >= parsed_args.args.len) return error.InvalidArguments;
            try mentions.append(allocator, parsed_args.args[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--reply-to")) {
            if (reply_to != null or i >= parsed_args.args.len) return error.InvalidArguments;
            reply_to = parsed_args.args[i];
            i += 1;
            continue;
        }

        return error.InvalidArguments;
    }

    if (room_id == null or message == null) return error.InvalidArguments;

    return .{
        .command = .{ .send = .{
            .room_id = room_id.?,
            .message = message.?,
            .mentions = mentions,
            .reply_to = reply_to,
        } },
        .output_mode = parsed_args.output_mode,
    };
}

fn parseChatCli(allocator: std.mem.Allocator, args: []const []const u8) !ParsedCli {
    const parsed_args = parseOutputModeArgs(args);
    var user_id: ?[]const u8 = null;
    var message: ?[]const u8 = null;
    var reply_to: ?[]const u8 = null;
    var mentions: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer mentions.deinit(allocator);

    var i: usize = 0;
    while (i < parsed_args.args.len) {
        const flag = parsed_args.args[i];
        i += 1;

        if (std.mem.eql(u8, flag, "--user")) {
            if (user_id != null or i >= parsed_args.args.len) return error.InvalidArguments;
            user_id = parsed_args.args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--message")) {
            if (message != null or i >= parsed_args.args.len) return error.InvalidArguments;
            message = parsed_args.args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--mention")) {
            if (i >= parsed_args.args.len) return error.InvalidArguments;
            try mentions.append(allocator, parsed_args.args[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, flag, "--reply-to")) {
            if (reply_to != null or i >= parsed_args.args.len) return error.InvalidArguments;
            reply_to = parsed_args.args[i];
            i += 1;
            continue;
        }

        return error.InvalidArguments;
    }

    if (user_id == null or message == null) return error.InvalidArguments;

    return .{
        .command = .{ .chat = .{
            .user_id = user_id.?,
            .message = message.?,
            .mentions = mentions,
            .reply_to = reply_to,
        } },
        .output_mode = parsed_args.output_mode,
    };
}

fn renderRuntimeHealthForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const health = try runtime_read_mod.readMatrixRuntimeHealth(&store, allocator);
    defer health.deinit(allocator);
    try ops_render_mod.renderRuntimeHealth(writer, health, mode);
}

fn renderRuntimeReadinessForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const readiness = try runtime_read_mod.readMatrixRuntimeReadiness(&store, allocator);
    defer readiness.deinit(allocator);
    try ops_render_mod.renderRuntimeReadiness(writer, readiness, mode);
}

fn renderRuntimeStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readRuntimeStatus(&store, allocator, std.time.milliTimestamp());
    defer status.deinit(allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, mode);
}

pub fn sendRoomEvent(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    key_manager: *key_manager_mod.KeyManager,
    room_id: []const u8,
    event_type: []const u8,
    content_json: []const u8,
) ![]u8 {
    return runtime_send_mod.sendRoomEvent(
        allocator,
        key_manager,
        sender_user_id,
        room_id,
        event_type,
        content_json,
    );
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

pub fn sendToDeviceRaw(
    matrix: *client_mod.MatrixClient,
    event_type: []const u8,
    txn_id: []const u8,
    messages_json: []const u8,
) !void {
    try runtime_send_mod.sendToDeviceRaw(matrix, event_type, txn_id, messages_json);
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        try printUsage(stdout);
        return;
    }

    if (isReadOnlyCommand(args[0])) {
        return ops_surface_mod.run(allocator, args, stdout, stderr);
    }

    var out = stdout;
    const err_writer = stderr;
    var parsed = parseCli(allocator, args) catch |parse_err| {
        try printUsage(err_writer);
        return parse_err;
    };
    defer parsed.deinit(allocator);

    switch (parsed.command) {
        .send, .chat => return error.NotImplemented,
        else => {},
    }

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    switch (parsed.command) {
        .rooms => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const rooms = try runtime_read_mod.listJoinedRooms(&store, allocator);
            defer {
                for (rooms) |*room| room.deinit(allocator);
                allocator.free(rooms);
            }
            try ops_render_mod.renderRoomSummaries(out, rooms, parsed.output_mode);
        },
        .sync_status => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const status = try runtime_read_mod.readSyncStatus(&store, allocator, std.time.milliTimestamp());
            defer status.deinit(allocator);
            try ops_render_mod.renderSyncStatus(out, status, parsed.output_mode);
        },
        .runtime_status => {
            try renderRuntimeStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .members => |members| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const rows = try runtime_read_mod.listRoomMembers(&store, allocator, members.room_id);
            defer {
                for (rows) |*row| row.deinit(allocator);
                allocator.free(rows);
            }
            try ops_render_mod.renderMemberSummaries(out, rows, parsed.output_mode);
        },
        .history => |history| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const events = try runtime_read_mod.readNormalizedRoomHistory(&store, allocator, history.room_id, history.limit);
            defer {
                for (events) |*event| event.deinit(allocator);
                allocator.free(events);
            }
            try ops_render_mod.renderHistoryEvents(out, events, parsed.output_mode);
        },
        .runtime_health => {
            try renderRuntimeHealthForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .runtime_readiness => {
            try renderRuntimeReadinessForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .send => {
            return error.NotImplemented;
        },
        .chat => {
            return error.NotImplemented;
        },
        .send_room => |send_room| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path);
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

            const event_id = try sendRoomEvent(
                allocator,
                ops_client.creds.user_id,
                &key_manager,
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
            var store = try openStoreForCredentials(allocator, creds_path);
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

            try sendToDeviceRaw(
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
            var store = try openStoreForCredentials(allocator, creds_path);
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

            try requestConfigForSelectedAgent(
                allocator,
                .{ .matrix = &ops_client.matrix, .unseal_api = &api },
                request_config.selector,
                request_config.reason,
                ops_client.creds.user_id,
                &key_manager,
            );
            try out.writeAll("ok\n");
        },
    }
}

pub fn printUsage(writer: anytype) !void {
    var out = writer;
    try out.writeAll(
        \\Usage:
        \\  unseal ops
        \\
        \\Read commands:
        \\  unseal ops rooms [--json]
        \\  unseal ops members <room-id> [--json]
        \\  unseal ops history <room-id> [limit] [--json]
        \\  unseal ops runtime-status [--json]
        \\
        \\Messaging commands:
        \\  unseal ops send --room <room-id> --message <text> [--mention <user-id> ...] [--reply-to <event-id>]
        \\  unseal ops chat --user <user-id> --message <text> [--mention <user-id> ...] [--reply-to <event-id>]
        \\
        \\Raw/debug commands:
        \\  unseal ops send-room-raw <room-id> <event-type> <content-json>
        \\  unseal ops send-to-device-raw <event-type> <txn-id> <messages-json>
        \\
        \\Advanced compatibility commands:
        \\  unseal ops sync-status [--json]
        \\  unseal ops runtime-health [--json]
        \\  unseal ops runtime-readiness [--json]
        \\  unseal ops request-config <agent-selector> [reason]
        \\
        \\Examples:
        \\  unseal ops runtime-status --json
        \\  unseal ops send --room !ops:hs --message "hello"
        \\
    );
}

fn isReadOnlyCommand(cmd: []const u8) bool {
    return std.mem.eql(u8, cmd, "rooms") or
        std.mem.eql(u8, cmd, "sync-status") or
        std.mem.eql(u8, cmd, "runtime-status") or
        std.mem.eql(u8, cmd, "members") or
        std.mem.eql(u8, cmd, "history");
}

const LoadedOpsClient = struct {
    creds: unseal_setup.Credentials,
    matrix: client_mod.MatrixClient,

    fn deinit(self: *LoadedOpsClient, allocator: std.mem.Allocator) void {
        self.matrix.deinit();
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
    var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    errdefer creds.deinit(allocator);

    var client: LoadedOpsClient = undefined;
    client.creds = creds;
    client.matrix = client_mod.MatrixClient.init(
        allocator,
        client.creds.homeserver,
        client.creds.access_token,
        client.creds.device_id,
        opsTransport,
    );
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

fn matrixDbPath(allocator: std.mem.Allocator, creds_path: []const u8) ![]u8 {
    var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    defer creds.deinit(allocator);
    return unseal_setup.matrixDbPath(allocator, creds.homeserver, creds.user_id, creds.device_id, creds_path);
}

fn openStoreForCredentials(allocator: std.mem.Allocator, creds_path: []const u8) !store_mod.MatrixStore {
    std.debug.assert(build_options.enable_sqlite);
    var creds = (try unseal_setup.loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    defer creds.deinit(allocator);
    return unseal_setup.openMatrixStoreForCredentials(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
}

fn absolutePathExists(path: []const u8) bool {
    std.fs.accessAbsolute(path, .{}) catch return false;
    return true;
}

fn extractServerName(user_id: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, user_id, ':') orelse return user_id;
    if (colon + 1 >= user_id.len) return user_id;
    return user_id[colon + 1 ..];
}

fn parseOutputModeArgs(args: []const []const u8) struct {
    args: []const []const u8,
    output_mode: ops_render_mod.OutputMode,
} {
    if (args.len > 0 and std.mem.eql(u8, args[args.len - 1], "--json")) {
        return .{
            .args = args[0 .. args.len - 1],
            .output_mode = .json,
        };
    }

    return .{
        .args = args,
        .output_mode = .text,
    };
}

test "parseCli parses history with explicit limit" {
    var parsed = try parseCli(std.testing.allocator, &.{ "history", "!ops:hs", "5" });
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .history => |history| {
            try std.testing.expectEqualStrings("!ops:hs", history.room_id);
            try std.testing.expectEqual(@as(u32, 5), history.limit);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses sync-status with no arguments" {
    var parsed = try parseCli(std.testing.allocator, &.{"sync-status"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .sync_status => {},
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses runtime-health with no arguments" {
    var parsed = try parseCli(std.testing.allocator, &.{"runtime-health"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .runtime_health => {},
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses targeted send-to-device and raw variant" {
    var targeted = try parseCli(std.testing.allocator, &.{
        "send-to-device",
        "@cloud-bot:hs.example",
        "CLOUDDEV",
        events_mod.EVENT_A2D,
        "{\"msgtype\":\"context.request\",\"content\":{}}",
    });
    defer targeted.deinit(std.testing.allocator);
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

    var raw = try parseCli(std.testing.allocator, &.{
        "send-to-device-raw",
        "m.room.encrypted",
        "txn-1",
        "{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"ciphertext\":{}}}}",
    });
    defer raw.deinit(std.testing.allocator);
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
    var parsed = try parseCli(std.testing.allocator, &.{ "request-config", "Cloud Agent", "initial" });
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .request_config => |request_config| {
            try std.testing.expectEqualStrings("Cloud Agent", request_config.selector);
            try std.testing.expectEqualStrings("initial", request_config.reason.?);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses runtime-readiness command" {
    var parsed = try parseCli(std.testing.allocator, &.{"runtime-readiness"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .runtime_readiness => {},
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses runtime-status command" {
    var parsed = try parseCli(std.testing.allocator, &.{"runtime-status"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .runtime_status => {},
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses send with room message mention and reply-to" {
    var parsed = try parseCli(std.testing.allocator, &.{
        "send",
        "--room",
        "!room:hs",
        "--message",
        "hello",
        "--mention",
        "@alice:hs",
        "--mention",
        "@bob:hs",
        "--reply-to",
        "$event",
    });
    defer parsed.deinit(std.testing.allocator);

    switch (parsed.command) {
        .send => |send| {
            try std.testing.expectEqualStrings("!room:hs", send.room_id);
            try std.testing.expectEqualStrings("hello", send.message);
            try std.testing.expectEqualStrings("$event", send.reply_to.?);
            try std.testing.expectEqual(@as(usize, 2), send.mentions.items.len);
            try std.testing.expectEqualStrings("@alice:hs", send.mentions.items[0]);
            try std.testing.expectEqualStrings("@bob:hs", send.mentions.items[1]);
            try std.testing.expectEqual(ops_render_mod.OutputMode.text, parsed.output_mode);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses send json mode" {
    var parsed = try parseCli(std.testing.allocator, &.{
        "send",
        "--room",
        "!room:hs",
        "--message",
        "hello",
        "--json",
    });
    defer parsed.deinit(std.testing.allocator);

    switch (parsed.command) {
        .send => |send| {
            try std.testing.expectEqualStrings("!room:hs", send.room_id);
            try std.testing.expectEqualStrings("hello", send.message);
            try std.testing.expectEqual(@as(usize, 0), send.mentions.items.len);
            try std.testing.expect(send.reply_to == null);
            try std.testing.expectEqual(ops_render_mod.OutputMode.json, parsed.output_mode);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses chat with user message mention and reply-to" {
    var parsed = try parseCli(std.testing.allocator, &.{
        "chat",
        "--user",
        "@alice:hs",
        "--message",
        "hello",
        "--mention",
        "@bob:hs",
        "--reply-to",
        "$event",
    });
    defer parsed.deinit(std.testing.allocator);

    switch (parsed.command) {
        .chat => |chat| {
            try std.testing.expectEqualStrings("@alice:hs", chat.user_id);
            try std.testing.expectEqualStrings("hello", chat.message);
            try std.testing.expectEqualStrings("$event", chat.reply_to.?);
            try std.testing.expectEqual(@as(usize, 1), chat.mentions.items.len);
            try std.testing.expectEqualStrings("@bob:hs", chat.mentions.items[0]);
            try std.testing.expectEqual(ops_render_mod.OutputMode.text, parsed.output_mode);
        },
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses chat json mode" {
    var parsed = try parseCli(std.testing.allocator, &.{
        "chat",
        "--user",
        "@alice:hs",
        "--message",
        "hello",
        "--json",
    });
    defer parsed.deinit(std.testing.allocator);

    switch (parsed.command) {
        .chat => |chat| {
            try std.testing.expectEqualStrings("@alice:hs", chat.user_id);
            try std.testing.expectEqualStrings("hello", chat.message);
            try std.testing.expectEqual(@as(usize, 0), chat.mentions.items.len);
            try std.testing.expect(chat.reply_to == null);
            try std.testing.expectEqual(ops_render_mod.OutputMode.json, parsed.output_mode);
        },
        else => return error.UnexpectedCommand,
    }
}

test "ops bare command prints grouped help" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Read commands:"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Messaging commands:"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops send --room <room-id> --message <text>"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops chat --user <user-id> --message <text>"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Raw/debug commands:"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Examples:"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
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

    const events = try runtime_read_mod.readNormalizedRoomHistory(&store, std.testing.allocator, "!alpha:hs", 10);
    defer {
        for (events) |*event| event.deinit(std.testing.allocator);
        std.testing.allocator.free(events);
    }

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(std.testing.allocator);
    {
        const writer = buffer.writer(std.testing.allocator);
        try ops_render_mod.renderRoomSummaries(writer, rooms, .text);
        try ops_render_mod.renderMemberSummaries(writer, members, .text);
        try ops_render_mod.renderHistoryEvents(writer, events, .text);
    }

    const expected =
        "!alpha:hs\tAlpha\tm.megolm.v1.aes-sha2\n" ++
        "!beta:hs\n" ++
        "@alice:hs\tjoin\tAlice\n" ++
        "100\t$ev1\t@alice:hs\thello\n";
    try std.testing.expectEqualStrings(expected, buffer.items);
}

test "ops rooms json renders normalized room summaries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
    try store.upsertRoom("!beta:hs", null, null);

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{ "rooms", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expectEqualStrings(
        "[{\"room_id\":\"!alpha:hs\",\"name\":\"Alpha\",\"encryption_algorithm\":\"m.megolm.v1.aes-sha2\"},{\"room_id\":\"!beta:hs\",\"name\":null,\"encryption_algorithm\":null}]\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops history json renders multi-event history array" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.insertRoomEvent(
        "$ev1",
        "!alpha:hs",
        "@alice:hs",
        "m.room.encrypted",
        "{\"ciphertext\":\"encrypted\"}",
        "{\"body\":\"hello\",\"msgtype\":\"m.text\"}",
        100,
    );
    try store.insertRoomEvent(
        "$ev2",
        "!alpha:hs",
        "@bob:hs",
        "m.room.message",
        "{\"body\":\"raw-2\"}",
        null,
        200,
    );

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{ "history", "!alpha:hs", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const array = switch (parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), array.items.len);

    var saw_ev1 = false;
    var saw_ev2 = false;
    for (array.items) |item| {
        const object = switch (item) {
            .object => |value| value,
            else => return error.ExpectedJsonObject,
        };
        const event_id = object.get("event_id").?.string;
        if (std.mem.eql(u8, event_id, "$ev1")) {
            saw_ev1 = true;
            try std.testing.expectEqualStrings("hello", object.get("body").?.string);
            try std.testing.expectEqualStrings("m.text", object.get("message_type").?.string);
            try std.testing.expectEqualStrings("m.room.encrypted", object.get("event_type").?.string);
        } else if (std.mem.eql(u8, event_id, "$ev2")) {
            saw_ev2 = true;
            try std.testing.expectEqualStrings("raw-2", object.get("body").?.string);
            try std.testing.expect(object.get("message_type").? == .null);
            try std.testing.expectEqualStrings("m.room.message", object.get("event_type").?.string);
        }
    }
    try std.testing.expect(saw_ev1);
    try std.testing.expect(saw_ev2);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops runtime status json renders consolidated runtime state" {
    const status = ops_models_mod.buildRuntimeStatus(
        .{
            .sync_token = try std.testing.allocator.dupe(u8, "s-sync-status"),
            .last_successful_sync_at_ms = 1_000,
            .freshness_age_ms = 500,
        },
        .{
            .state = .ready,
            .freshness_state = .fresh,
            .health = .{
                .state = .healthy,
                .last_sync_success_at = 1_000,
                .last_sync_failure_at = null,
                .consecutive_sync_failures = 0,
                .failure_error_name = null,
                .failure_error_message = null,
            },
        },
    );
    defer status.deinit(std.testing.allocator);

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(std.testing.allocator);
    const writer = buffer.writer(std.testing.allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, .json);

    try std.testing.expectEqualStrings(
        "{\"sync_status\":{\"sync_token\":\"s-sync-status\",\"last_successful_sync_at_ms\":1000,\"freshness_age_ms\":500},\"readiness\":{\"state\":\"ready\",\"freshness_state\":\"fresh\",\"health\":{\"state\":\"healthy\",\"last_sync_success_at\":1000,\"last_sync_failure_at\":null,\"consecutive_sync_failures\":0,\"failure_error_name\":null,\"failure_error_message\":null}}}\n",
        buffer.items,
    );
}

test "ops sync-status command renders persisted sync freshness without matrix transport" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.setSyncTokenAt("s-sync-status", 1_000);

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{"sync-status"}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.startsWith(
        u8,
        stdout_buf.items,
        "sync_token\ts-sync-status\nlast_successful_sync_at_ms\t1000\nsync_age_ms\t",
    ));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "sync_age_ms\t") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops runtime-status command renders consolidated runtime state as json" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.setSyncTokenAt("s-sync-status", 1_000);
    try store.recordSyncSuccess();

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{ "runtime-status", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.startsWith(
        u8,
        stdout_buf.items,
        "{\"sync_status\":{\"sync_token\":\"s-sync-status\",\"last_successful_sync_at_ms\":",
    ));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"readiness\":{\"state\":\"ready\",\"freshness_state\":\"fresh\"") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops sync-status command accepts writer interface pointers from entry wiring" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.setSyncTokenAt("s-sync-status", 1_000);

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: [1024]u8 = undefined;
    var stderr_buf: [1024]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);

    // Regression: entry passes `&writer.interface`; ops.run must compile and work with that wiring.
    try run(std.testing.allocator, &.{"sync-status"}, &stdout_writer.interface, &stderr_writer.interface);
}

test "openStoreForCredentials creates the profile-scoped Matrix store on first access" {
    const allocator = std.testing.allocator;
    try std.testing.expect(build_options.enable_sqlite);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const creds = unseal_setup.Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(allocator);
    }

    try unseal_setup.saveCredentials(allocator, creds_path, creds);

    const profile_db_path = try unseal_setup.matrixDbPath(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer allocator.free(profile_db_path);
    const profile_db_dir = std.fs.path.dirname(profile_db_path) orelse return error.ExpectedProfileDbDir;
    try std.testing.expectError(error.FileNotFound, std.fs.cwd().openDir(profile_db_dir, .{}));

    const flat_db_path = try std.fs.path.join(allocator, &.{ tmp_path, "matrix.db" });
    defer allocator.free(flat_db_path);

    var flat_store = try store_mod.MatrixStore.open(allocator, flat_db_path);
    defer flat_store.close();
    try flat_store.upsertRoom("!flat:hs", "Flat", null);

    // Regression: read/send commands must create and use the same profile-scoped store as bootstrap.
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();
    try store.upsertRoom("!profile:hs", "Profile", null);

    const rooms = try runtime_read_mod.listJoinedRooms(&store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }

    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!profile:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Profile", rooms[0].name.?);

    var profile_store = try store_mod.MatrixStore.open(allocator, profile_db_path);
    defer profile_store.close();
    const profile_rooms = try runtime_read_mod.listJoinedRooms(&profile_store, allocator);
    defer {
        for (profile_rooms) |*room| room.deinit(allocator);
        allocator.free(profile_rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), profile_rooms.len);
    try std.testing.expectEqualStrings("!profile:hs", profile_rooms[0].room_id);
}

test "ops runtime-health migrates a legacy matrix db without Matrix client access" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const flat_db_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "matrix.db" });
    defer std.testing.allocator.free(flat_db_path);
    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, flat_db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.recordSyncSuccess();
    }

    const profile_db_path = try unseal_setup.matrixDbPath(
        std.testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer std.testing.allocator.free(profile_db_path);
    try std.testing.expect(!absolutePathExists(profile_db_path));

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{"runtime-health"}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "status: healthy"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "last_sync_success_at:"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(absolutePathExists(profile_db_path));
}

test "ops runtime-readiness command reports ready for fresh healthy sync state" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    var store = try openStoreForCredentials(std.testing.allocator, creds_path);
    defer store.close();
    try store.recordSyncSuccess();

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{"runtime-readiness"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "readiness: ready"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "rollout_gate: pass"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

// Regression: runtime-readiness must stay local-store-only even if the homeserver
// value would make any accidental Matrix network access fail fast.
test "ops runtime-readiness command stays local on unreachable homeserver" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://127.0.0.1:9"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    var store = try openStoreForCredentials(std.testing.allocator, creds_path);
    defer store.close();
    try store.recordSyncSuccess();

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{"runtime-readiness"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "readiness: ready"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "rollout_gate: pass"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops runtime-readiness command reports not-ready when sync has never succeeded" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{"runtime-readiness"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "readiness: not-ready"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "rollout_gate: block"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops runtime-readiness command reports degraded on recent sync failure" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    var store = try openStoreForCredentials(std.testing.allocator, creds_path);
    defer store.close();
    try store.recordSyncFailure("TestSyncFailure", "syncOnce: TestSyncFailure");

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{"runtime-readiness"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "readiness: degraded"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "rollout_gate: block"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "last_sync_failure_error_name: TestSyncFailure"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

// Regression: readiness must remain a local-store-only read path even when the
// profile points at a homeserver that would fail if Matrix transport were used.
test "ops runtime-readiness command stays local with unreachable homeserver" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://127.0.0.1:9"),
        .access_token = try std.testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try std.testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    var store = try openStoreForCredentials(std.testing.allocator, creds_path);
    defer store.close();
    try store.recordSyncSuccess();

    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    defer std.testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    defer {
        if (previous_home_z) |value_z| {
            _ = c.setenv("HOME", value_z.ptr, 1);
            std.testing.allocator.free(value_z);
        } else {
            _ = c.unsetenv("HOME");
        }
        if (previous_home) |value| std.testing.allocator.free(value);
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{"runtime-readiness"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "readiness: ready"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

const CaptureState = struct {
    allocator: std.mem.Allocator,
    query_body: ?[]u8 = null,
    claim_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,
    send_url: ?[]u8 = null,
    send_body: ?[]u8 = null,
    sync_request_count: usize = 0,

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

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        state.sync_request_count += 1;
        return error.SyncRequestNotAllowed;
    }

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

    if (std.mem.indexOf(u8, req.url, "/rooms/") != null) {
        if (state.send_url) |value| allocator.free(value);
        if (state.send_body) |value| allocator.free(value);
        state.send_url = try allocator.dupe(u8, req.url);
        state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"event_id\":\"$event\"}"),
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

test "sendRoomEvent uses immediate Matrix send path" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(root);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ root, "matrix.db" });
    defer std.testing.allocator.free(db_path);

    var matrix = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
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

    const event_id = try sendRoomEvent(
        std.testing.allocator,
        "@local:hs.example",
        &key_manager,
        "!ops-room:hs.example",
        "m.room.message",
        "{\"body\":\"hello\"}",
    );
    defer std.testing.allocator.free(event_id);

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/rooms/%21ops-room%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expect(std.mem.indexOf(u8, event_id, "$") != null);
}

test "requestConfigForSelectedAgent targets selected Matrix user id" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(root);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ root, "matrix.db" });
    defer std.testing.allocator.free(db_path);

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

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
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

    try requestConfigForSelectedAgent(
        std.testing.allocator,
        .{ .matrix = &matrix, .unseal_api = &api },
        "Cloud Agent",
        "initial",
        "@local:hs.example",
        &key_manager,
    );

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

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(root);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ root, "matrix.db" });
    defer std.testing.allocator.free(db_path);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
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
