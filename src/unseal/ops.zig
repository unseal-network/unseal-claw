const std = @import("std");
const std_compat = @import("compat");
const builtin = @import("builtin");
const build_options = if (builtin.is_test)
    struct {
        pub const enable_sqlite = true;
    }
else
    @import("build_options");
const c = @cImport({
    @cInclude("stdlib.h");
});

const ROOM_KEY_BACKUP_PRIVATE_KEY_FILENAME = "room-key-backup-private-key.raw-base64";

const api_unseal_mod = @import("matrix/api_unseal.zig");
const client_mod = @import("matrix/client.zig");
const matrix_daemon_mod = @import("matrix/daemon.zig");
const events_mod = @import("matrix/events.zig");
const store_mod = @import("matrix/store.zig");
const device_verification_mod = @import("crypto/device_verification.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const megolm_mod = @import("crypto/megolm.zig");
const olm_mod = @import("crypto/olm.zig");
const room_key_backup_mod = @import("crypto/room_key_backup.zig");
const ops_models_mod = @import("runtime/ops_models.zig");
const runtime_read_mod = @import("runtime/read.zig");
const ops_render_mod = @import("runtime/ops_render.zig");
const ops_surface_mod = @import("runtime/ops_surface.zig");
const runtime_send_mod = @import("runtime/send.zig");
const unseal_setup = @import("setup.zig");

var ops_test_transport: if (builtin.is_test) ?client_mod.TransportFn else void = if (builtin.is_test) null else {};

pub const Command = union(enum) {
    rooms,
    account_data,
    runtime_status,
    devices,
    verification_status,
    to_device: struct {
        filter: store_mod.ToDeviceInboxFilter,
    },
    room_state: struct {
        room_id: []const u8,
    },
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
    send_to_device_raw: struct {
        event_type: []const u8,
        txn_id: []const u8,
        messages_json: []const u8,
    },
    repair: RepairCommand,
};

pub const RepairCommand = union(enum) {
    refresh_device_keys,
    request_room_key,
    export_keys,
    create_room_key_backup,
    import_keys: struct {
        source: []const u8,
    },
    restore_secret_storage: struct {
        recovery_key_file: []const u8,
    },
    restore_room_key_backup: struct {
        recovery_key_file: []const u8,
    },
    reset_olm_session: struct {
        sender_key: []const u8,
    },
    rotate_outbound_session: struct {
        room_id: []const u8,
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
    if (std.mem.eql(u8, cmd, "account-data")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .account_data, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "runtime-status")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .runtime_status, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "devices")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .devices, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "verification-status")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 0) return error.InvalidArguments;
        return .{ .command = .verification_status, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "repair")) {
        if (args.len < 2) return error.InvalidArguments;
        const repair_cmd = args[1];
        if (std.mem.eql(u8, repair_cmd, "refresh-device-keys")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 0) return error.InvalidArguments;
            return .{ .command = .{ .repair = .refresh_device_keys }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "request-room-key")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 0) return error.InvalidArguments;
            return .{ .command = .{ .repair = .request_room_key }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "export-keys")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 0) return error.InvalidArguments;
            return .{ .command = .{ .repair = .export_keys }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "create-room-key-backup")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 0) return error.InvalidArguments;
            return .{ .command = .{ .repair = .create_room_key_backup }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "import-keys")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 1) return error.InvalidArguments;
            return .{ .command = .{ .repair = .{ .import_keys = .{ .source = parsed.args[0] } } }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "restore-secret-storage")) {
            const parsed = parseOutputModeArgs(args[2..]);
            var recovery_key_file: ?[]const u8 = null;
            var i: usize = 0;
            while (i < parsed.args.len) {
                const flag = parsed.args[i];
                i += 1;

                if (std.mem.eql(u8, flag, "--recovery-key-file")) {
                    if (recovery_key_file != null or i >= parsed.args.len) return error.InvalidArguments;
                    recovery_key_file = parsed.args[i];
                    i += 1;
                    continue;
                }

                return error.InvalidArguments;
            }

            if (recovery_key_file == null) return error.InvalidArguments;
            return .{ .command = .{ .repair = .{ .restore_secret_storage = .{ .recovery_key_file = recovery_key_file.? } } }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "restore-room-key-backup")) {
            const parsed = parseOutputModeArgs(args[2..]);
            var recovery_key_file: ?[]const u8 = null;
            var i: usize = 0;
            while (i < parsed.args.len) {
                const flag = parsed.args[i];
                i += 1;

                if (std.mem.eql(u8, flag, "--recovery-key-file")) {
                    if (recovery_key_file != null or i >= parsed.args.len) return error.InvalidArguments;
                    recovery_key_file = parsed.args[i];
                    i += 1;
                    continue;
                }

                return error.InvalidArguments;
            }

            if (recovery_key_file == null) return error.InvalidArguments;
            return .{ .command = .{ .repair = .{ .restore_room_key_backup = .{ .recovery_key_file = recovery_key_file.? } } }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "reset-olm-session")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 1) return error.InvalidArguments;
            return .{ .command = .{ .repair = .{ .reset_olm_session = .{ .sender_key = parsed.args[0] } } }, .output_mode = parsed.output_mode };
        }
        if (std.mem.eql(u8, repair_cmd, "rotate-outbound-session")) {
            const parsed = parseOutputModeArgs(args[2..]);
            if (parsed.args.len != 1) return error.InvalidArguments;
            return .{ .command = .{ .repair = .{ .rotate_outbound_session = .{ .room_id = parsed.args[0] } } }, .output_mode = parsed.output_mode };
        }
        return error.UnknownCommand;
    }
    if (std.mem.eql(u8, cmd, "to-device")) {
        const parsed = parseOutputModeArgs(args[1..]);
        var filter = store_mod.ToDeviceInboxFilter{};
        var i: usize = 0;
        while (i < parsed.args.len) {
            const flag = parsed.args[i];
            i += 1;

            if (std.mem.eql(u8, flag, "--event-type")) {
                if (filter.event_type != null or i >= parsed.args.len) return error.InvalidArguments;
                filter.event_type = parsed.args[i];
                i += 1;
                continue;
            }
            if (std.mem.eql(u8, flag, "--inner-type")) {
                if (filter.inner_type != null or i >= parsed.args.len) return error.InvalidArguments;
                filter.inner_type = parsed.args[i];
                i += 1;
                continue;
            }
            if (std.mem.eql(u8, flag, "--sender")) {
                if (filter.sender != null or i >= parsed.args.len) return error.InvalidArguments;
                filter.sender = parsed.args[i];
                i += 1;
                continue;
            }
            if (std.mem.eql(u8, flag, "--transaction-id")) {
                if (filter.transaction_id != null or i >= parsed.args.len) return error.InvalidArguments;
                filter.transaction_id = parsed.args[i];
                i += 1;
                continue;
            }

            return error.InvalidArguments;
        }

        return .{ .command = .{ .to_device = .{ .filter = filter } }, .output_mode = parsed.output_mode };
    }
    if (std.mem.eql(u8, cmd, "room-state")) {
        const parsed = parseOutputModeArgs(args[1..]);
        if (parsed.args.len != 1) return error.InvalidArguments;
        return .{ .command = .{ .room_state = .{ .room_id = parsed.args[0] } }, .output_mode = parsed.output_mode };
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
    if (std.mem.eql(u8, cmd, "send-room-raw")) {
        if (args.len != 4) return error.InvalidArguments;
        return .{ .command = .{ .send_room = .{
            .room_id = args[1],
            .event_type = args[2],
            .content_json = args[3],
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

fn renderRuntimeStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readRuntimeStatus(&store, allocator, std_compat.time.milliTimestamp());
    defer status.deinit(allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, mode);
}

fn renderDevicesForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const devices = try runtime_read_mod.listKnownDevices(&store, allocator);
    defer {
        for (devices) |*device| device.deinit(allocator);
        allocator.free(devices);
    }

    try ops_render_mod.renderDeviceSummaries(writer, devices, mode);
}

fn renderVerificationStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readVerificationStatus(&store, allocator);
    defer status.deinit(allocator);

    try ops_render_mod.renderVerificationStatus(writer, status, mode);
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

pub fn sendRoomMessage(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    key_manager: *key_manager_mod.KeyManager,
    room_id: []const u8,
    message: []const u8,
    mentions: []const []const u8,
    reply_to: ?[]const u8,
) !ops_models_mod.SendResult {
    return runtime_send_mod.sendRoomMessage(
        allocator,
        key_manager,
        sender_user_id,
        room_id,
        message,
        mentions,
        reply_to,
    );
}

pub fn sendChatMessage(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    key_manager: *key_manager_mod.KeyManager,
    target_user_id: []const u8,
    message: []const u8,
    mentions: []const []const u8,
    reply_to: ?[]const u8,
) !ops_models_mod.SendResult {
    return runtime_send_mod.sendDirectMessage(
        allocator,
        store,
        matrix,
        key_manager,
        sender_user_id,
        target_user_id,
        message,
        mentions,
        reply_to,
    );
}

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn sendRouteKindString(kind: ops_models_mod.SendRouteKind) []const u8 {
    return switch (kind) {
        .room => "room",
        .direct_message => "direct_message",
    };
}

fn directMessageResolutionString(resolution: ops_models_mod.DirectMessageResolution) []const u8 {
    return switch (resolution) {
        .existing => "existing",
        .created => "created",
    };
}

fn renderSendResult(writer: anytype, result: ops_models_mod.SendResult, mode: ops_render_mod.OutputMode) !void {
    switch (mode) {
        .text => {
            if (result.event_id) |event_id| {
                try writer.print("{s}\n", .{event_id});
            } else {
                try writer.writeAll("<no-event-id>\n");
            }
        },
        .json => {
            try writer.writeByte('{');
            try writer.writeAll("\"destination\":");
            try writeJsonString(writer, result.destination);
            try writer.writeAll(",\"route_kind\":");
            try writeJsonString(writer, sendRouteKindString(result.route_kind));
            try writer.writeAll(",\"direct_message_resolution\":");
            if (result.direct_message_resolution) |resolution| {
                try writeJsonString(writer, directMessageResolutionString(resolution));
            } else {
                try writer.writeAll("null");
            }
            try writer.writeAll(",\"direct_message_route\":");
            if (result.direct_message_route) |route| {
                try writer.writeByte('{');
                try writer.writeAll("\"room_id\":");
                try writeJsonString(writer, result.destination);
                try writer.writeAll(",\"resolution\":");
                try writeJsonString(writer, directMessageResolutionString(route.resolution));
                try writer.writeAll(",\"last_confirmed_at_ms\":");
                if (route.last_confirmed_at_ms) |confirmed_at_ms| {
                    try writer.print("{d}", .{confirmed_at_ms});
                } else {
                    try writer.writeAll("null");
                }
                try writer.writeByte('}');
            } else {
                try writer.writeAll("null");
            }
            try writer.writeAll(",\"target_user_id\":");
            if (result.target_user_id) |target_user_id| {
                try writeJsonString(writer, target_user_id);
            } else {
                try writer.writeAll("null");
            }
            try writer.writeAll(",\"event_type\":");
            try writeJsonString(writer, result.event_type);
            try writer.writeAll(",\"event_id\":");
            if (result.event_id) |event_id| {
                try writeJsonString(writer, event_id);
            } else {
                try writer.writeAll("null");
            }
            try writer.writeAll(",\"transaction_id\":");
            if (result.transaction_id) |transaction_id| {
                try writeJsonString(writer, transaction_id);
            } else {
                try writer.writeAll("null");
            }
            try writer.writeByte('}');
            try writer.writeByte('\n');
        },
    }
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

fn appendUniqueOwnedString(
    allocator: std.mem.Allocator,
    items: *std.ArrayListUnmanaged([]u8),
    value: []const u8,
) !void {
    for (items.items) |existing| {
        if (std.mem.eql(u8, existing, value)) return;
    }
    try items.append(allocator, try allocator.dupe(u8, value));
}

fn collectRefreshDeviceKeyTargets(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    self_user_id: []const u8,
) ![][]u8 {
    var targets: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (targets.items) |target| allocator.free(target);
        targets.deinit(allocator);
    }

    try appendUniqueOwnedString(allocator, &targets, self_user_id);

    const rooms = try runtime_read_mod.listJoinedRooms(store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }

    for (rooms) |room| {
        const members = try runtime_read_mod.listRoomMembers(store, allocator, room.room_id);
        defer {
            for (members) |*member| member.deinit(allocator);
            allocator.free(members);
        }

        for (members) |member| {
            if (!std.mem.eql(u8, member.membership, "join")) continue;
            try appendUniqueOwnedString(allocator, &targets, member.user_id);
        }
    }

    return try targets.toOwnedSlice(allocator);
}

fn repairCommandName(repair: RepairCommand) []const u8 {
    return switch (repair) {
        .refresh_device_keys => "refresh-device-keys",
        .request_room_key => "request-room-key",
        .export_keys => "export-keys",
        .create_room_key_backup => "create-room-key-backup",
        .import_keys => "import-keys",
        .restore_secret_storage => "restore-secret-storage",
        .restore_room_key_backup => "restore-room-key-backup",
        .reset_olm_session => "reset-olm-session",
        .rotate_outbound_session => "rotate-outbound-session",
    };
}

fn renderRepairOk(
    writer: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    detail: ?[]const u8,
) !void {
    const repair_name = repairCommandName(repair);
    switch (mode) {
        .text => {
            try writer.print("repair\t{s}\tok", .{repair_name});
            if (detail) |detail_text| {
                try writer.print("\t{s}", .{detail_text});
            }
            try writer.writeByte('\n');
        },
        .json => {
            try writer.writeByte('{');
            try writer.writeAll("\"repair\":");
            try writeJsonString(writer, repair_name);
            try writer.writeAll(",\"status\":");
            try writeJsonString(writer, "ok");
            if (detail) |detail_text| {
                try writer.writeAll(",\"detail\":");
                try writeJsonString(writer, detail_text);
            }
            try writer.writeByte('}');
            try writer.writeByte('\n');
        },
    }
}

fn renderRepairNotSupported(
    stdout: anytype,
    stderr: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    reason: []const u8,
) !void {
    switch (mode) {
        .text => try stderr.print("repair\t{s}\tnot-supported\t{s}\n", .{ repairCommandName(repair), reason }),
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "not-supported");
            try stdout.writeAll(",\"reason\":");
            try writeJsonString(stdout, reason);
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn renderRepairNoTarget(
    stdout: anytype,
    stderr: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    reason: []const u8,
) !void {
    _ = stderr;
    switch (mode) {
        .text => try stdout.print("repair\t{s}\tno-target\t{s}\n", .{ repairCommandName(repair), reason }),
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "no-target");
            try stdout.writeAll(",\"reason\":");
            try writeJsonString(stdout, reason);
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn countRows(store: *const store_mod.MatrixStore, sql: []const u8) !u32 {
    if (!build_options.enable_sqlite) return error.SqliteDisabled;
    var stmt: ?*store_mod.c.sqlite3_stmt = null;
    if (store_mod.c.sqlite3_prepare_v2(store.db, sql.ptr, @intCast(sql.len), &stmt, null) != store_mod.c.SQLITE_OK) {
        return error.SqlitePrepareFailed;
    }
    defer _ = store_mod.c.sqlite3_finalize(stmt);

    if (store_mod.c.sqlite3_step(stmt) != store_mod.c.SQLITE_ROW) return error.SqliteStepFailed;
    return @intCast(store_mod.c.sqlite3_column_int(stmt, 0));
}

fn renderRepairInvalidInput(
    stdout: anytype,
    stderr: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    reason: []const u8,
) !void {
    switch (mode) {
        .text => try stderr.print("repair\t{s}\tinvalid\t{s}\n", .{ repairCommandName(repair), reason }),
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "invalid");
            try stdout.writeAll(",\"reason\":");
            try writeJsonString(stdout, reason);
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn renderRecoveryKeyTransferOk(
    stdout: anytype,
    stderr: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    summary: ops_models_mod.MatrixRecoveryKeyTransferSummary,
    recovery_mode: store_mod.RecoveryModeMarkers,
) !void {
    switch (mode) {
        .text => {
            try stdout.print("repair\t{s}\tok\n", .{repairCommandName(repair)});
            try ops_render_mod.renderMatrixRecoveryKeyTransferSummary(stdout, summary, .text);
            try stdout.writeAll("transfer.local_state_persisted\ttrue\n");
            try stdout.writeAll("transfer.network_request_sent\tfalse\n");
            try stdout.writeAll("transfer.partial_success\tfalse\n");
            try stdout.print("recovery_needed\t{}\n", .{recovery_mode.recovery_needed});
            if (recovery_mode.recovery_reason) |value| {
                try stdout.print("recovery_reason\t{s}\n", .{value});
            } else {
                try stdout.writeAll("recovery_reason\t<none>\n");
            }
        },
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "ok");
            try stdout.writeAll(",\"summary\":");
            try stdout.writeByte('{');
            try stdout.writeAll("\"format_version\":");
            try stdout.print("{d}", .{summary.format_version});
            try stdout.writeAll(",\"has_olm_account\":");
            try stdout.print("{}", .{summary.has_olm_account});
            try stdout.writeAll(",\"olm_session_count\":");
            try stdout.print("{d}", .{summary.olm_session_count});
            try stdout.writeAll(",\"pending_olm_session_count\":");
            try stdout.print("{d}", .{summary.pending_olm_session_count});
            try stdout.writeAll(",\"megolm_inbound_count\":");
            try stdout.print("{d}", .{summary.megolm_inbound_count});
            try stdout.writeAll(",\"megolm_outbound_count\":");
            try stdout.print("{d}", .{summary.megolm_outbound_count});
            try stdout.writeAll(",\"device_key_count\":");
            try stdout.print("{d}", .{summary.device_key_count});
            try stdout.writeAll(",\"trust_payloads_present\":");
            try stdout.print("{}", .{summary.trust_payloads_present});
            try stdout.writeByte('}');
            try stdout.writeAll(",\"transfer\":{");
            try stdout.writeAll("\"local_state_persisted\":true");
            try stdout.writeAll(",\"network_request_sent\":false");
            try stdout.writeAll(",\"partial_success\":false");
            try stdout.writeByte('}');
            try stdout.writeAll(",\"recovery_needed\":");
            try stdout.print("{}", .{recovery_mode.recovery_needed});
            try stdout.writeAll(",\"recovery_reason\":");
            if (recovery_mode.recovery_reason) |value| {
                try writeJsonString(stdout, value);
            } else {
                try stdout.writeAll("null");
            }
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
    _ = stderr;
}

fn renderRequestRoomKeyOkJson(
    stdout: anytype,
    repair: RepairCommand,
    request: struct {
        room_id: []const u8,
        sender: []const u8,
        sender_key: []const u8,
        target_device_id: []const u8,
        session_id: []const u8,
        event_id: []const u8,
    },
) !void {
    try stdout.writeByte('{');
    try stdout.writeAll("\"repair\":");
    try writeJsonString(stdout, repairCommandName(repair));
    try stdout.writeAll(",\"status\":");
    try writeJsonString(stdout, "ok");
    try stdout.writeAll(",\"request\":{");
    try stdout.writeAll("\"local_state_reserved\":true");
    try stdout.writeAll(",\"network_request_sent\":true");
    try stdout.writeAll(",\"bounded\":true");
    try stdout.writeAll(",\"request_count\":1");
    try stdout.writeAll(",\"room_id\":");
    try writeJsonString(stdout, request.room_id);
    try stdout.writeAll(",\"sender\":");
    try writeJsonString(stdout, request.sender);
    try stdout.writeAll(",\"sender_key\":");
    try writeJsonString(stdout, request.sender_key);
    try stdout.writeAll(",\"target_device_id\":");
    try writeJsonString(stdout, request.target_device_id);
    try stdout.writeAll(",\"session_id\":");
    try writeJsonString(stdout, request.session_id);
    try stdout.writeAll(",\"event_id\":");
    try writeJsonString(stdout, request.event_id);
    try stdout.writeByte('}');
    try stdout.writeByte('}');
    try stdout.writeByte('\n');
}

fn renderRefreshDeviceKeysOkJson(
    stdout: anytype,
    repair: RepairCommand,
    target_count: u32,
    success_count: u32,
    failure_count: u32,
) !void {
    try stdout.writeByte('{');
    try stdout.writeAll("\"repair\":");
    try writeJsonString(stdout, repairCommandName(repair));
    try stdout.writeAll(",\"status\":");
    try writeJsonString(stdout, "ok");
    try stdout.writeAll(",\"refresh\":{");
    try stdout.writeAll("\"scope\":");
    try writeJsonString(stdout, "current-profile+joined-room-members");
    try stdout.writeAll(",\"target_count\":");
    try stdout.print("{d}", .{target_count});
    try stdout.writeAll(",\"success_count\":");
    try stdout.print("{d}", .{success_count});
    try stdout.writeAll(",\"failure_count\":");
    try stdout.print("{d}", .{failure_count});
    try stdout.writeAll(",\"partial_success\":");
    try stdout.print("{}", .{failure_count > 0});
    try stdout.writeAll(",\"local_state_persisted\":true");
    try stdout.writeAll(",\"network_request_sent\":true");
    try stdout.writeByte('}');
    try stdout.writeByte('}');
    try stdout.writeByte('\n');
}

fn renderRefreshDeviceKeysFailureJson(
    stdout: anytype,
    repair: RepairCommand,
    target_count: u32,
    success_count: u32,
    failure_count: u32,
    err: anyerror,
) !void {
    try stdout.writeByte('{');
    try stdout.writeAll("\"repair\":");
    try writeJsonString(stdout, repairCommandName(repair));
    try stdout.writeAll(",\"status\":");
    try writeJsonString(stdout, if (success_count > 0) "partial-failure" else "failed");
    try stdout.writeAll(",\"refresh\":{");
    try stdout.writeAll("\"scope\":");
    try writeJsonString(stdout, "current-profile+joined-room-members");
    try stdout.writeAll(",");
    try stdout.writeAll("\"target_count\":");
    try stdout.print("{d}", .{target_count});
    try stdout.writeAll(",\"success_count\":");
    try stdout.print("{d}", .{success_count});
    try stdout.writeAll(",\"failure_count\":");
    try stdout.print("{d}", .{failure_count});
    try stdout.writeAll(",\"partial_success\":");
    try stdout.print("{}", .{success_count > 0 and failure_count > 0});
    try stdout.writeAll(",\"local_state_persisted\":");
    try stdout.print("{}", .{success_count > 0});
    try stdout.writeAll(",\"network_request_sent\":");
    try stdout.print("{}", .{success_count > 0});
    try stdout.writeAll(",\"error_name\":");
    try writeJsonString(stdout, @errorName(err));
    try stdout.writeByte('}');
    try stdout.writeByte('}');
    try stdout.writeByte('\n');
}

fn renderRecoveryKeyExportOk(
    stdout: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    summary: store_mod.RecoveryKeyBundleSummary,
    bundle_json: []const u8,
) !void {
    switch (mode) {
        .text => {
            try stdout.writeAll(bundle_json);
            try stdout.writeByte('\n');
        },
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "ok");
            try stdout.writeAll(",\"summary\":{");
            try stdout.writeAll("\"format_version\":");
            try stdout.print("{d}", .{summary.format_version});
            try stdout.writeAll(",\"has_olm_account\":");
            try stdout.print("{}", .{summary.has_olm_account});
            try stdout.writeAll(",\"olm_session_count\":");
            try stdout.print("{d}", .{summary.olm_session_count});
            try stdout.writeAll(",\"pending_olm_session_count\":");
            try stdout.print("{d}", .{summary.pending_olm_session_count});
            try stdout.writeAll(",\"megolm_inbound_count\":");
            try stdout.print("{d}", .{summary.megolm_inbound_count});
            try stdout.writeAll(",\"megolm_outbound_count\":");
            try stdout.print("{d}", .{summary.megolm_outbound_count});
            try stdout.writeAll(",\"device_key_count\":");
            try stdout.print("{d}", .{summary.device_key_count});
            try stdout.writeAll(",\"trust_payloads_present\":");
            try stdout.print("{}", .{summary.trust_payloads_present});
            try stdout.writeByte('}');
            try stdout.writeAll(",\"export\":{");
            try stdout.writeAll("\"local_state_written\":true");
            try stdout.writeAll(",\"network_request_sent\":false");
            try stdout.writeAll(",\"partial_success\":false");
            try stdout.writeByte('}');
            try stdout.writeAll(",\"bundle\":");
            try stdout.writeAll(bundle_json);
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn restoreStatusString(status: device_verification_mod.DeviceVerification.SecretStorageRestoreStatus) []const u8 {
    return switch (status) {
        .restored => "restored",
        .unavailable => "unavailable",
        .incomplete => "incomplete",
        .invalid_key => "invalid-key",
    };
}

fn renderSecretStorageRestoreResult(
    stdout: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    result: device_verification_mod.DeviceVerification.SecretStorageRestoreResult,
) !void {
    switch (mode) {
        .text => {
            try stdout.print("repair\t{s}\t{s}\n", .{ repairCommandName(repair), restoreStatusString(result.status) });
            try stdout.print("restore.remote_trust_updated\t{}\n", .{result.remote_trust_updated});
            try stdout.print("restore.local_state_persisted\t{}\n", .{result.local_state_persisted});
            try stdout.print("restore.recovery_needed_cleared\t{}\n", .{result.recovery_marker_cleared});
            try stdout.print("restore.partial_success\t{}\n", .{result.status == .incomplete});
            if (result.reason) |reason| {
                try stdout.print("restore.reason\t{s}\n", .{reason});
            } else {
                try stdout.writeAll("restore.reason\t<none>\n");
            }
        },
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, restoreStatusString(result.status));
            try stdout.writeAll(",\"restore\":{");
            try stdout.writeAll("\"remote_trust_updated\":");
            try stdout.print("{}", .{result.remote_trust_updated});
            try stdout.writeAll(",\"local_state_persisted\":");
            try stdout.print("{}", .{result.local_state_persisted});
            try stdout.writeAll(",\"recovery_needed_cleared\":");
            try stdout.print("{}", .{result.recovery_marker_cleared});
            try stdout.writeAll(",\"partial_success\":");
            try stdout.print("{}", .{result.status == .incomplete});
            try stdout.writeAll(",\"reason\":");
            if (result.reason) |reason| {
                try writeJsonString(stdout, reason);
            } else {
                try stdout.writeAll("null");
            }
            try stdout.writeByte('}');
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

const RoomKeyBackupRestoreResult = struct {
    downloaded_sessions: u32,
    skipped_sessions: u32,
    imported_sessions: u32,
    repaired_events: u32,
};

const CreatedRoomKeyBackupVersion = struct {
    version: []u8,

    pub fn deinit(self: CreatedRoomKeyBackupVersion, allocator: std.mem.Allocator) void {
        allocator.free(self.version);
    }
};

fn parseCreatedRoomKeyBackupVersion(allocator: std.mem.Allocator, json: []const u8) !CreatedRoomKeyBackupVersion {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.CreateRoomKeyBackupFailed,
    };
    const version = switch (root.get("version") orelse return error.CreateRoomKeyBackupFailed) {
        .string => |value| value,
        else => return error.CreateRoomKeyBackupFailed,
    };

    return .{ .version = try allocator.dupe(u8, version) };
}

fn renderCreateRoomKeyBackupResult(
    stdout: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    version: []const u8,
    public_key: []const u8,
    recovery_key_path: []const u8,
    local_state_persisted: bool,
    persist_error: ?anyerror,
) !void {
    const status = if (local_state_persisted) "ok" else "partial-failure";
    switch (mode) {
        .text => {
            try stdout.print("repair\t{s}\t{s}\n", .{ repairCommandName(repair), status });
            try stdout.print("backup.version\t{s}\n", .{version});
            try stdout.print("backup.public_key\t{s}\n", .{public_key});
            try stdout.print("backup.recovery_key_format\t{s}\n", .{room_key_backup_mod.RAW_BACKUP_PRIVATE_KEY_FORMAT});
            try stdout.print("backup.recovery_key_path\t{s}\n", .{recovery_key_path});
            try stdout.print("backup.local_state_persisted\t{}\n", .{local_state_persisted});
            if (persist_error) |err| {
                try stdout.print("backup.local_state_error\t{s}\n", .{@errorName(err)});
            } else {
                try stdout.writeAll("backup.local_state_error\t<none>\n");
            }
        },
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, status);
            try stdout.writeAll(",\"version\":");
            try writeJsonString(stdout, version);
            try stdout.writeAll(",\"public_key\":");
            try writeJsonString(stdout, public_key);
            try stdout.writeAll(",\"recovery_key_format\":");
            try writeJsonString(stdout, room_key_backup_mod.RAW_BACKUP_PRIVATE_KEY_FORMAT);
            try stdout.writeAll(",\"recovery_key_path\":");
            try writeJsonString(stdout, recovery_key_path);
            try stdout.writeAll(",\"local_state_persisted\":");
            try stdout.print("{}", .{local_state_persisted});
            try stdout.writeAll(",\"local_state_error\":");
            if (persist_error) |err| {
                try writeJsonString(stdout, @errorName(err));
            } else {
                try stdout.writeAll("null");
            }
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn roomKeyBackupPrivateKeyPath(allocator: std.mem.Allocator, creds_path: []const u8) ![]u8 {
    const config_dir = std.fs.path.dirname(creds_path) orelse ".";
    return std.fs.path.join(allocator, &.{ config_dir, ROOM_KEY_BACKUP_PRIVATE_KEY_FILENAME });
}

fn createPrivateKeyFile(path: []const u8) !std.fs.File {
    const flags: std.fs.File.CreateFlags = .{
        .truncate = true,
        .mode = 0o600,
    };
    if (std.fs.path.isAbsolute(path)) {
        return std.fs.createFileAbsolute(path, flags);
    }
    return std_compat.fs.cwd().createFile(path, flags);
}

fn deletePrivateKeyFile(path: []const u8) void {
    if (std.fs.path.isAbsolute(path)) {
        std.fs.deleteFileAbsolute(path) catch {};
        return;
    }
    std_compat.fs.cwd().deleteFile(path) catch {};
}

fn storeRoomKeyBackupPrivateKey(path: []const u8, recovery_key: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| {
        try std_compat.fs.cwd().makePath(parent);
    }

    var file = try createPrivateKeyFile(path);
    defer file.close();
    errdefer deletePrivateKeyFile(path);
    if (builtin.os.tag != .windows) {
        try file.chmod(0o600);
    }
    try file.writeAll(recovery_key);
}

fn renderRoomKeyBackupRestoreResult(
    stdout: anytype,
    repair: RepairCommand,
    mode: ops_render_mod.OutputMode,
    result: RoomKeyBackupRestoreResult,
) !void {
    switch (mode) {
        .text => try stdout.print(
            "repair\t{s}\tok\tdownloaded_sessions={d}\tskipped_sessions={d}\timported_sessions={d}\trepaired_events={d}\n",
            .{
                repairCommandName(repair),
                result.downloaded_sessions,
                result.skipped_sessions,
                result.imported_sessions,
                result.repaired_events,
            },
        ),
        .json => {
            try stdout.writeByte('{');
            try stdout.writeAll("\"repair\":");
            try writeJsonString(stdout, repairCommandName(repair));
            try stdout.writeAll(",\"status\":");
            try writeJsonString(stdout, "ok");
            try stdout.writeAll(",\"downloaded_sessions\":");
            try stdout.print("{d}", .{result.downloaded_sessions});
            try stdout.writeAll(",\"skipped_sessions\":");
            try stdout.print("{d}", .{result.skipped_sessions});
            try stdout.writeAll(",\"imported_sessions\":");
            try stdout.print("{d}", .{result.imported_sessions});
            try stdout.writeAll(",\"repaired_events\":");
            try stdout.print("{d}", .{result.repaired_events});
            try stdout.writeByte('}');
            try stdout.writeByte('\n');
        },
    }
}

fn repairArgsWantJson(args: []const []const u8) bool {
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--json")) return true;
    }
    return false;
}

fn findDeviceIdByIdentityKey(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    user_id: []const u8,
    identity_key: []const u8,
) !?[]u8 {
    const devices = try store.listDeviceKeysForUser(allocator, user_id);
    defer {
        for (devices) |device| device.deinit(allocator);
        allocator.free(devices);
    }

    for (devices) |device| {
        if (std.mem.eql(u8, device.identity_key, identity_key)) {
            return try allocator.dupe(u8, device.device_id);
        }
    }
    return null;
}

fn restoreRoomKeyBackup(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    key_manager: *key_manager_mod.KeyManager,
    backup_private_key: [32]u8,
) !RoomKeyBackupRestoreResult {
    const version_body = try matrix.getRoomKeyBackupVersion();
    defer allocator.free(version_body);

    const backup_version = try room_key_backup_mod.parseBackupVersion(allocator, version_body, false);
    defer backup_version.deinit(allocator);

    const derived_public_key = try room_key_backup_mod.deriveBackupPublicKeyBase64(allocator, backup_private_key);
    defer allocator.free(derived_public_key);
    if (!std.mem.eql(u8, backup_version.public_key, derived_public_key)) {
        return error.InvalidRecoveryKeyInput;
    }

    const keys_body = try matrix.getRoomKeyBackupKeys(backup_version.version);
    defer allocator.free(keys_body);

    const parsed_keys = try room_key_backup_mod.parseRoomKeyBackupKeysJsonBestEffort(allocator, backup_private_key, keys_body);
    defer parsed_keys.deinit(allocator);

    var result = RoomKeyBackupRestoreResult{
        .downloaded_sessions = parsed_keys.total_sessions,
        .skipped_sessions = parsed_keys.skipped_sessions,
        .imported_sessions = 0,
        .repaired_events = 0,
    };

    const pickle_key = key_manager.derivePickleKey();
    for (parsed_keys.sessions) |restored| {
        const inbound = megolm_mod.MegolmInboundSession.initFromKey(allocator, restored.session_key) catch |err| switch (err) {
            error.MegolmInitFailed => {
                result.skipped_sessions += 1;
                continue;
            },
            else => return err,
        };
        defer inbound.deinit(allocator);

        const pickled = try inbound.pickle(allocator, &pickle_key);
        defer allocator.free(pickled);

        try store.saveMegolmInbound(
            restored.session_id,
            restored.room_id,
            restored.sender_key,
            restored.sender_signing_key,
            pickled,
            restored.first_message_index,
            false,
        );
        result.imported_sessions += 1;
        result.repaired_events += try matrix_daemon_mod.retryPendingRoomEventDecryptions(
            key_manager_mod.KeyManager,
            allocator,
            store,
            key_manager,
            restored.sender_key,
            restored.session_id,
        );
    }

    if (result.imported_sessions > 0) try store.recordRoomKeyImport();
    try store.recordRoomKeyBackupStatus(.{
        .version = backup_version.version,
        .public_key = backup_version.public_key,
        .trusted = true,
        .enabled = true,
        .last_error = null,
    });
    return result;
}

fn renderRepairParseErrorJson(
    stdout: anytype,
    repair_subcommand: ?[]const u8,
    parse_err: anyerror,
) !void {
    try stdout.writeByte('{');
    try stdout.writeAll("\"command\":");
    try writeJsonString(stdout, "repair");
    try stdout.writeAll(",\"repair\":");
    if (repair_subcommand) |subcommand| {
        try writeJsonString(stdout, subcommand);
    } else {
        try stdout.writeAll("null");
    }
    try stdout.writeAll(",\"status\":");
    try writeJsonString(stdout, "error");
    try stdout.writeAll(",\"error\":");
    try writeJsonString(stdout, @errorName(parse_err));
    try stdout.writeByte('}');
    try stdout.writeByte('\n');
}

fn runRepairCommand(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    repair: RepairCommand,
    stdout: anytype,
    stderr: anytype,
    mode: ops_render_mod.OutputMode,
) !void {
    switch (repair) {
        .export_keys => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();
            var bundle_buf: std.ArrayListUnmanaged(u8) = .empty;
            defer bundle_buf.deinit(allocator);
            const summary = store.writeRecoveryKeyBundleJson(bundle_buf.writer(allocator), allocator) catch |err| switch (err) {
                error.MissingRecoveryAccount => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "no Olm account stored");
                    return err;
                },
                else => return err,
            };
            try renderRecoveryKeyExportOk(stdout, repair, mode, summary, bundle_buf.items);
        },
        .import_keys => |import_keys| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const bundle_json = loadRecoveryBundleSourceJson(allocator, import_keys.source) catch |err| switch (err) {
                error.InvalidRecoveryBundle => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "recovery bundle source unreadable");
                    return err;
                },
                else => return err,
            };
            defer allocator.free(bundle_json);

            const summary = store.importRecoveryKeyBundleJson(allocator, bundle_json) catch |err| switch (err) {
                error.InvalidRecoveryBundle => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "malformed or unsupported recovery bundle");
                    return err;
                },
                error.UnsupportedRecoveryBundleVersion => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "unsupported recovery bundle version");
                    return err;
                },
                else => return err,
            };

            const recovery_mode = try store.loadRecoveryModeMarkers(allocator);
            defer recovery_mode.deinit(allocator);

            try renderRecoveryKeyTransferOk(stdout, stderr, repair, mode, ops_models_mod.MatrixRecoveryKeyTransferSummary{
                .format_version = summary.format_version,
                .has_olm_account = summary.has_olm_account,
                .olm_session_count = summary.olm_session_count,
                .pending_olm_session_count = summary.pending_olm_session_count,
                .megolm_inbound_count = summary.megolm_inbound_count,
                .megolm_outbound_count = summary.megolm_outbound_count,
                .device_key_count = summary.device_key_count,
                .trust_payloads_present = summary.trust_payloads_present,
            }, recovery_mode);
        },
        .create_room_key_backup => {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const existing_body = ops_client.matrix.getRoomKeyBackupVersion() catch |err| switch (err) {
                error.RoomKeyBackupVersionUnavailable => null,
                else => return err,
            };
            if (existing_body) |body| {
                allocator.free(body);
                try renderRepairNoTarget(stdout, stderr, repair, mode, "server room key backup already exists");
                return;
            }

            var created = try room_key_backup_mod.createRoomKeyBackup(allocator);
            defer created.deinit(allocator);

            const recovery_key_path = try roomKeyBackupPrivateKeyPath(allocator, creds_path);
            defer allocator.free(recovery_key_path);

            try storeRoomKeyBackupPrivateKey(recovery_key_path, created.recovery_key);
            var keep_recovery_key_file = false;
            errdefer if (!keep_recovery_key_file) deletePrivateKeyFile(recovery_key_path);

            const response_body = try ops_client.matrix.createRoomKeyBackupVersion(created.auth_data_json);
            keep_recovery_key_file = true;
            defer allocator.free(response_body);

            const created_version = try parseCreatedRoomKeyBackupVersion(allocator, response_body);
            defer created_version.deinit(allocator);

            store.recordRoomKeyBackupStatus(.{
                .version = created_version.version,
                .public_key = created.public_key,
                .trusted = true,
                .enabled = true,
                .last_error = null,
            }) catch |err| {
                try renderCreateRoomKeyBackupResult(
                    stdout,
                    repair,
                    mode,
                    created_version.version,
                    created.public_key,
                    recovery_key_path,
                    false,
                    err,
                );
                return err;
            };

            try renderCreateRoomKeyBackupResult(
                stdout,
                repair,
                mode,
                created_version.version,
                created.public_key,
                recovery_key_path,
                true,
                null,
            );
        },
        .restore_secret_storage => |restore_secret_storage| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();
            const recovery_key = loadRecoveryKeyFile(allocator, restore_secret_storage.recovery_key_file) catch |err| switch (err) {
                error.InvalidRecoveryKeyInput => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "recovery key file unreadable or empty");
                    return err;
                },
                else => return err,
            };
            defer allocator.free(recovery_key);
            var device_verification = device_verification_mod.DeviceVerification.init(
                allocator,
                ops_client.creds.homeserver,
                ops_client.creds.access_token,
                ops_client.creds.device_id,
                ops_client.creds.user_id,
                false,
            );
            defer device_verification.deinit();

            const result = try device_verification.restoreCrossSigningFromRecoveryKey(
                ops_client.matrix.transport,
                &store,
                recovery_key,
            );
            defer result.deinit(allocator);

            try renderSecretStorageRestoreResult(stdout, repair, mode, result);
        },
        .restore_room_key_backup => |restore_backup| {
            var ops_client = try loadOpsClient(allocator, creds_path);
            defer ops_client.deinit(allocator);
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const recovery_key_input = loadRecoveryKeyFile(allocator, restore_backup.recovery_key_file) catch |err| switch (err) {
                error.InvalidRecoveryKeyInput => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "recovery key file unreadable or empty");
                    return err;
                },
                else => return err,
            };
            defer {
                @memset(recovery_key_input, 0);
                allocator.free(recovery_key_input);
            }

            var backup_private_key = parseBackupPrivateKeyInput(recovery_key_input) catch |parse_err| switch (parse_err) {
                error.InvalidRecoveryKeyInput => blk: {
                    var device_verification = device_verification_mod.DeviceVerification.init(
                        allocator,
                        ops_client.creds.homeserver,
                        ops_client.creds.access_token,
                        ops_client.creds.device_id,
                        ops_client.creds.user_id,
                        false,
                    );
                    defer device_verification.deinit();
                    break :blk device_verification.restoreMegolmBackupPrivateKeyFromRecoveryKey(
                        ops_client.matrix.transport,
                        recovery_key_input,
                    ) catch |err| switch (err) {
                        error.InvalidRecoveryKeyInput => {
                            try renderRepairInvalidInput(stdout, stderr, repair, mode, "recovery key file must contain a raw 32-byte backup private key or a Matrix recovery key that unlocks m.megolm_backup.v1");
                            return err;
                        },
                        error.SecretStorageUnavailable => {
                            try renderRepairInvalidInput(stdout, stderr, repair, mode, "Matrix secret storage is unavailable for m.megolm_backup.v1");
                            return err;
                        },
                        error.MegolmBackupSecretUnavailable => {
                            try renderRepairInvalidInput(stdout, stderr, repair, mode, "Matrix secret storage does not contain m.megolm_backup.v1");
                            return err;
                        },
                        else => return err,
                    };
                },
                else => return parse_err,
            };
            defer @memset(backup_private_key[0..], 0);

            var key_manager = try key_manager_mod.KeyManager.init(
                allocator,
                &store,
                &ops_client.matrix,
                ops_client.creds.device_id,
                extractServerName(ops_client.creds.user_id),
            );
            defer key_manager.deinit();

            const result = restoreRoomKeyBackup(
                allocator,
                &store,
                &ops_client.matrix,
                &key_manager,
                backup_private_key,
            ) catch |err| switch (err) {
                error.InvalidRecoveryKeyInput => {
                    try renderRepairInvalidInput(stdout, stderr, repair, mode, "raw 32-byte backup private key does not derive the active backup public key; Matrix recovery-key derivation is unsupported");
                    return err;
                },
                else => return err,
            };

            try renderRoomKeyBackupRestoreResult(stdout, repair, mode, result);
        },
        .request_room_key => {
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

            const repair_target = try store.reserveNextRoomEventRepairRequest(allocator) orelse {
                try renderRepairNoTarget(stdout, stderr, repair, mode, "no pending undecryptable room events");
                return;
            };
            defer repair_target.deinit(allocator);

            const maybe_target_device_id = blk: {
                errdefer store.requeueRoomEventRepairRequest(repair_target.event_id) catch {};
                break :blk try findDeviceIdByIdentityKey(
                    allocator,
                    &store,
                    repair_target.sender,
                    repair_target.sender_key,
                );
            };
            const target_device_id = maybe_target_device_id orelse {
                try store.requeueRoomEventRepairRequest(repair_target.event_id);
                try renderRepairNoTarget(stdout, stderr, repair, mode, "no matching device key for the stored sender key");
                return;
            };
            defer allocator.free(target_device_id);

            {
                errdefer store.requeueRoomEventRepairRequest(repair_target.event_id) catch {};
                try key_manager.requestRoomKeyRepair(
                    allocator,
                    repair_target.sender,
                    target_device_id,
                    repair_target.room_id,
                    repair_target.sender_key,
                    repair_target.session_id,
                    repair_target.event_id,
                );
            }

            switch (mode) {
                .text => try renderRepairOk(stdout, repair, mode, "local_state=requested; network_request=sent; bounded=1"),
                .json => try renderRequestRoomKeyOkJson(stdout, repair, .{
                    .room_id = repair_target.room_id,
                    .sender = repair_target.sender,
                    .sender_key = repair_target.sender_key,
                    .target_device_id = target_device_id,
                    .session_id = repair_target.session_id,
                    .event_id = repair_target.event_id,
                }),
            }
        },
        .refresh_device_keys => {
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

            const targets = try collectRefreshDeviceKeyTargets(allocator, &store, ops_client.creds.user_id);
            defer {
                for (targets) |target| allocator.free(target);
                allocator.free(targets);
            }

            var first_error: ?anyerror = null;
            var attempted: bool = false;
            var saw_failure: bool = false;
            var success_count: u32 = 0;
            var failure_count: u32 = 0;
            const REFRESH_DEVICE_KEYS_BATCH_SIZE: usize = 64;
            var start: usize = 0;
            while (start < targets.len) {
                const end = @min(start + REFRESH_DEVICE_KEYS_BATCH_SIZE, targets.len);
                const batch = targets[start..end];
                attempted = true;
                key_manager.refreshDeviceKeysForUsers(allocator, batch) catch |err| {
                    if (batch.len > 1) {
                        for (batch) |target_user_id| {
                            key_manager.refreshDeviceKeysForUser(allocator, target_user_id) catch |single_err| {
                                saw_failure = true;
                                failure_count += 1;
                                if (first_error == null) first_error = single_err;
                                store.recordDeviceKeyRefreshFailure(
                                    target_user_id,
                                    @errorName(single_err),
                                    "repair refresh-device-keys failed",
                                ) catch {};
                                continue;
                            };
                            success_count += 1;
                        }
                        start = end;
                        continue;
                    }
                    saw_failure = true;
                    failure_count += @as(u32, @intCast(batch.len));
                    if (first_error == null) first_error = err;
                    for (batch) |target_user_id| {
                        store.recordDeviceKeyRefreshFailure(
                            target_user_id,
                            @errorName(err),
                            "repair refresh-device-keys failed",
                        ) catch {};
                    }
                    start = end;
                    continue;
                };
                success_count += @as(u32, @intCast(batch.len));
                start = end;
            }

            if (attempted and !saw_failure) {
                store.clearDeviceKeyRefreshFailure() catch {};
            }

            if (first_error) |err| {
                if (mode == .json) {
                    try renderRefreshDeviceKeysFailureJson(stdout, repair, @as(u32, @intCast(targets.len)), success_count, failure_count, err);
                    return error.RefreshDeviceKeysFailed;
                }
                try stderr.print("repair\trefresh-device-keys\tfailed\t{s}\n", .{@errorName(err)});
                return err;
            }

            switch (mode) {
                .text => try renderRepairOk(stdout, repair, mode, "scope=current-profile+joined-room-members"),
                .json => try renderRefreshDeviceKeysOkJson(stdout, repair, @as(u32, @intCast(targets.len)), success_count, failure_count),
            }
        },
        .reset_olm_session => |reset_olm_session| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();
            try store.resetOlmSessionsForSenderKey(reset_olm_session.sender_key);
            try renderRepairOk(stdout, repair, mode, "idempotent; no-op if no matching sender key exists");
        },
        .rotate_outbound_session => |rotate_outbound_session| {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();
            try store.deleteMegolmOutbound(rotate_outbound_session.room_id);
            try renderRepairOk(stdout, repair, mode, "idempotent; no-op if no matching room exists");
        },
    }
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        try printUsage(stdout);
        return;
    }
    if (std.mem.eql(u8, args[0], "help") or std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h")) {
        try printUsage(stdout);
        return;
    }

    if (isReadOnlyCommand(args[0])) {
        return ops_surface_mod.run(allocator, args, stdout, stderr);
    }

    var out = stdout;
    const err_writer = stderr;
    var parsed = parseCli(allocator, args) catch |parse_err| {
        if (args.len > 0 and std.mem.eql(u8, args[0], "repair") and repairArgsWantJson(args)) {
            const repair_subcommand = if (args.len > 1 and !std.mem.eql(u8, args[1], "--json")) args[1] else null;
            try renderRepairParseErrorJson(out, repair_subcommand, parse_err);
            return parse_err;
        }
        try printUsage(err_writer);
        return parse_err;
    };
    defer parsed.deinit(allocator);

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    switch (parsed.command) {
        .rooms => {
            var store = try openStoreForCredentials(allocator, creds_path);
            defer store.close();

            const rooms = try runtime_read_mod.listRooms(&store, allocator);
            defer {
                for (rooms) |*room| room.deinit(allocator);
                allocator.free(rooms);
            }
            try ops_render_mod.renderRoomSummaries(out, rooms, parsed.output_mode);
        },
        .account_data => {
            try ops_surface_mod.renderAccountDataForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .runtime_status => {
            try renderRuntimeStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .devices => {
            try renderDevicesForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .verification_status => {
            try renderVerificationStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode);
        },
        .to_device => |to_device| {
            try ops_surface_mod.renderToDeviceForCredentialsPath(
                allocator,
                creds_path,
                to_device.filter,
                out,
                parsed.output_mode,
            );
        },
        .room_state => |room_state| {
            try ops_surface_mod.renderRoomStateForCredentialsPath(
                allocator,
                creds_path,
                room_state.room_id,
                out,
                parsed.output_mode,
            );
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
        .repair => |repair| {
            try runRepairCommand(allocator, creds_path, repair, out, err_writer, parsed.output_mode);
        },
        .send => |send| {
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

            const result = try sendRoomMessage(
                allocator,
                ops_client.creds.user_id,
                &key_manager,
                send.room_id,
                send.message,
                send.mentions.items,
                send.reply_to,
            );
            defer result.deinit(allocator);

            try renderSendResult(out, result, parsed.output_mode);
        },
        .chat => |chat| {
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

            const result = try sendChatMessage(
                allocator,
                ops_client.creds.user_id,
                &store,
                &ops_client.matrix,
                &key_manager,
                chat.user_id,
                chat.message,
                chat.mentions.items,
                chat.reply_to,
            );
            defer result.deinit(allocator);

            try renderSendResult(out, result, parsed.output_mode);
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
        \\  unseal ops account-data [--json]
        \\  unseal ops members <room-id> [--json]
        \\  unseal ops history <room-id> [limit] [--json]
        \\  unseal ops room-state <room-id> [--json]
        \\  unseal ops runtime-status [--json]
        \\  unseal ops devices [--json]
        \\  unseal ops verification-status [--json]
        \\  unseal ops to-device [--event-type <type>] [--inner-type <type>] [--sender <user-id>] [--transaction-id <txn>] [--json]
        \\
        \\Repair commands:
        \\  repair commands may mutate local store and/or send Matrix network requests
        \\  repair refresh-device-keys refreshes the current profile user plus joined-room members only
        \\  repair request-room-key reserves the oldest eligible repair candidate locally, then sends one Matrix room-key request, or reports no-target
        \\  repair export-keys writes a deterministic local recovery bundle to stdout; no Matrix request is sent
        \\  repair create-room-key-backup creates a server-side room-key backup only when none exists and stores the raw 32-byte backup private key locally with owner-only permissions
        \\  repair import-keys <bundle-json-or-path> restores a bounded local recovery bundle and updates local recovery state
        \\  repair restore-secret-storage --recovery-key-file <path> restores cross-signing state from secret storage when available and may be partial
        \\  repair restore-room-key-backup --recovery-key-file <path> downloads server-side room-key backup using a raw backup private key or Matrix recovery key with m.megolm_backup.v1 in secret storage
        \\  repair reset-olm-session and repair rotate-outbound-session are idempotent and may no-op if nothing matches
        \\  unseal ops repair refresh-device-keys [--json]
        \\  unseal ops repair request-room-key [--json]
        \\  unseal ops repair export-keys [--json]
        \\  unseal ops repair create-room-key-backup [--json]
        \\  unseal ops repair import-keys <bundle-json-or-path> [--json]
        \\  unseal ops repair restore-secret-storage --recovery-key-file <path> [--json]
        \\  unseal ops repair restore-room-key-backup --recovery-key-file <path> [--json]
        \\  unseal ops repair reset-olm-session <sender-key> [--json]
        \\  unseal ops repair rotate-outbound-session <room-id> [--json]
        \\
        \\Messaging commands:
        \\  unseal ops send --room <room-id> --message <text> [--mention <user-id> ...] [--reply-to <event-id>]
        \\  unseal ops chat --user <user-id> --message <text> [--mention <user-id> ...] [--reply-to <event-id>]
        \\
        \\Raw/debug commands:
        \\  unseal ops send-room-raw <room-id> <event-type> <content-json>
        \\  unseal ops send-to-device-raw <event-type> <txn-id> <messages-json>
        \\
        \\Examples:
        \\  unseal ops runtime-status --json
        \\  unseal ops send --room !ops:hs --message "hello"
        \\
    );
}

fn isReadOnlyCommand(cmd: []const u8) bool {
    return std.mem.eql(u8, cmd, "rooms") or
        std.mem.eql(u8, cmd, "account-data") or
        std.mem.eql(u8, cmd, "runtime-status") or
        std.mem.eql(u8, cmd, "devices") or
        std.mem.eql(u8, cmd, "verification-status") or
        std.mem.eql(u8, cmd, "to-device") or
        std.mem.eql(u8, cmd, "room-state") or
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

fn currentOpsTransport() client_mod.TransportFn {
    if (builtin.is_test) {
        if (ops_test_transport) |transport| return transport;
    }
    return opsTransport;
}

fn base58EncodeForTest(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
    var digits = try allocator.alloc(u8, input.len * 2 + 1);
    defer allocator.free(digits);

    var digits_len: usize = 1;
    digits[0] = 0;

    for (input) |byte| {
        var carry: u32 = byte;
        var i: usize = 0;
        while (i < digits_len) : (i += 1) {
            const value: u32 = @as(u32, digits[i]) * 256 + carry;
            digits[i] = @intCast(value % 58);
            carry = value / 58;
        }
        while (carry > 0) {
            digits[digits_len] = @intCast(carry % 58);
            digits_len += 1;
            carry /= 58;
        }
    }

    var leading_zero_count: usize = 0;
    while (leading_zero_count < input.len and input[leading_zero_count] == 0) {
        leading_zero_count += 1;
    }

    const out = try allocator.alloc(u8, leading_zero_count + digits_len);
    errdefer allocator.free(out);

    var out_index: usize = 0;
    while (out_index < leading_zero_count) : (out_index += 1) {
        out[out_index] = alphabet[0];
    }

    var digit_index: usize = 0;
    while (digit_index < digits_len) : (digit_index += 1) {
        out[leading_zero_count + digit_index] = alphabet[digits[digits_len - 1 - digit_index]];
    }

    return out;
}

fn buildRecoveryKeyForTest(allocator: std.mem.Allocator, raw_key: [32]u8) ![]u8 {
    var payload: [35]u8 = undefined;
    payload[0] = 0x8b;
    payload[1] = 0x01;
    @memcpy(payload[2..34], &raw_key);

    var parity: u8 = 0;
    for (payload[0..34]) |byte| {
        parity ^= byte;
    }
    payload[34] = parity;

    return base58EncodeForTest(allocator, payload[0..35]);
}

fn ssssHkdfForTest(key: [32]u8, info: []const u8) [64]u8 {
    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    const salt = [_]u8{0} ** 8;

    var prk: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&prk, &key, &salt);

    var t1_input = [_]u8{0} ** (256 + 1);
    const t1_len = info.len + 1;
    @memcpy(t1_input[0..info.len], info);
    t1_input[info.len] = 0x01;

    var t1: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&t1, t1_input[0..t1_len], &prk);

    var t2_input = [_]u8{0} ** (32 + 256 + 1);
    @memcpy(t2_input[0..32], &t1);
    @memcpy(t2_input[32 .. 32 + info.len], info);
    t2_input[32 + info.len] = 0x02;
    const t2_len = 32 + info.len + 1;

    var t2: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&t2, t2_input[0..t2_len], &prk);

    var out: [64]u8 = undefined;
    @memcpy(out[0..32], &t1);
    @memcpy(out[32..64], &t2);
    return out;
}

fn aesCtr256ForTest(aes_key: [32]u8, counter: [16]u8, src: []const u8, dst: []u8) void {
    const Aes256 = std.crypto.core.aes.Aes256;
    const block_size = 16;

    var ctr = counter;
    var i: usize = 0;
    while (i < src.len) {
        var keystream: [block_size]u8 = undefined;
        const enc = Aes256.initEnc(aes_key);
        enc.encrypt(&keystream, &ctr);

        const chunk = @min(block_size, src.len - i);
        for (0..chunk) |j| {
            dst[i + j] = src[i + j] ^ keystream[j];
        }

        var carry: u16 = 1;
        var k: usize = 15;
        while (carry > 0 and k >= 8) {
            carry += ctr[k];
            ctr[k] = @intCast(carry & 0xff);
            carry >>= 8;
            if (k == 8) break;
            k -= 1;
        }

        i += chunk;
    }
}

fn buildSecretStorageKeyInfoBodyForTest(
    allocator: std.mem.Allocator,
    raw_key: [32]u8,
) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    var iv: [16]u8 = [_]u8{0} ** 16;
    var iv_b64_buf: [32]u8 = undefined;
    const iv_b64 = encoder.encode(&iv_b64_buf, iv[0..]);

    const check_km = ssssHkdfForTest(raw_key, "");
    const check_aes_key: [32]u8 = check_km[0..32].*;
    const check_hmac_key: [32]u8 = check_km[32..64].*;
    var zero32 = [_]u8{0} ** 32;
    var check_ciphertext: [32]u8 = undefined;
    aesCtr256ForTest(check_aes_key, iv, zero32[0..], check_ciphertext[0..]);

    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    var check_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&check_mac, check_ciphertext[0..], &check_hmac_key);
    var check_mac_b64_buf: [64]u8 = undefined;
    const check_mac_b64 = encoder.encode(&check_mac_b64_buf, check_mac[0..]);

    return std.fmt.allocPrint(
        allocator,
        "{{\"iv\":\"{s}\",\"mac\":\"{s}\"}}",
        .{ iv_b64, check_mac_b64 },
    );
}

fn buildSsssEncryptedSecretBodyForTest(
    allocator: std.mem.Allocator,
    raw_key: [32]u8,
    secret_name: []const u8,
    plaintext: []const u8,
) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    var iv: [16]u8 = [_]u8{0} ** 16;
    var iv_b64_buf: [32]u8 = undefined;
    const iv_b64 = encoder.encode(&iv_b64_buf, iv[0..]);

    const secret_km = ssssHkdfForTest(raw_key, secret_name);
    const secret_aes_key: [32]u8 = secret_km[0..32].*;
    const secret_hmac_key: [32]u8 = secret_km[32..64].*;

    const secret_ciphertext = try allocator.alloc(u8, plaintext.len);
    defer allocator.free(secret_ciphertext);
    aesCtr256ForTest(secret_aes_key, iv, plaintext, secret_ciphertext);

    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    var secret_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&secret_mac, secret_ciphertext, &secret_hmac_key);
    var secret_mac_b64_buf: [64]u8 = undefined;
    const secret_mac_b64 = encoder.encode(&secret_mac_b64_buf, secret_mac[0..]);

    const secret_ciphertext_b64 = try allocator.alloc(u8, encoder.calcSize(secret_ciphertext.len));
    defer allocator.free(secret_ciphertext_b64);
    _ = encoder.encode(secret_ciphertext_b64, secret_ciphertext);

    return std.fmt.allocPrint(
        allocator,
        "{{\"encrypted\":{{\"restore-key\":{{\"iv\":\"{s}\",\"ciphertext\":\"{s}\",\"mac\":\"{s}\"}}}}}}",
        .{ iv_b64, secret_ciphertext_b64, secret_mac_b64 },
    );
}

const RestoreTransportMode = enum {
    unavailable,
    incomplete,
};

var restore_transport_mode: RestoreTransportMode = .unavailable;
var restore_transport_key_info_body_override: ?[]const u8 = null;
var restore_transport_secret_body_override: ?[]const u8 = null;

fn restoreSecretStorageTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "m.secret_storage.default_key") != null) {
        return switch (restore_transport_mode) {
            .unavailable => .{
                .status = 404,
                .body = try allocator.dupe(u8, "{}"),
            },
            .incomplete => .{
                .status = 200,
                .body = try allocator.dupe(u8, "{\"key\":\"restore-key\"}"),
            },
        };
    }

    if (std.mem.indexOf(u8, req.url, "m.secret_storage.key.restore-key") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                restore_transport_key_info_body_override orelse
                    "{\"iv\":\"AAAAAAAAAAAAAAAAAAAAAA==\",\"mac\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\"}",
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "account_data/m.cross_signing.self_signing") != null or
        std.mem.indexOf(u8, req.url, "account_data/m.megolm_backup.v1") != null)
    {
        if (restore_transport_secret_body_override) |body| {
            return .{
                .status = 200,
                .body = try allocator.dupe(u8, body),
            };
        }
        return switch (restore_transport_mode) {
            .unavailable => .{
                .status = 404,
                .body = try allocator.dupe(u8, "{}"),
            },
            .incomplete => .{
                .status = 200,
                .body = try allocator.dupe(u8, "{}"),
            },
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/signatures/upload") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return .{
        .status = 500,
        .body = try allocator.dupe(u8, "unexpected restore transport call"),
    };
}

var restore_room_key_backup_version_body: ?[]const u8 = null;
var restore_room_key_backup_keys_body: ?[]const u8 = null;

fn restoreRoomKeyBackupTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/room_keys/version") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, restore_room_key_backup_version_body orelse return error.MissingBackupVersionBody),
        };
    }
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/room_keys/keys?version=7") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, restore_room_key_backup_keys_body orelse return error.MissingBackupKeysBody),
        };
    }

    return .{
        .status = 500,
        .body = try allocator.dupe(u8, "unexpected room key backup transport call"),
    };
}

fn restoreRoomKeyBackupWithSecretStorageTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "m.secret_storage.") != null or
        std.mem.indexOf(u8, req.url, "account_data/m.megolm_backup.v1") != null)
    {
        return restoreSecretStorageTransport(allocator, req);
    }
    return restoreRoomKeyBackupTransport(allocator, req);
}

const CreateRoomKeyBackupTransportMode = enum {
    missing,
    existing,
    server_error,
};

var create_room_key_backup_transport_mode: CreateRoomKeyBackupTransportMode = .missing;
var create_room_key_backup_post_count: u32 = 0;
var create_room_key_backup_last_post_body: ?[]u8 = null;

fn createRoomKeyBackupTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/room_keys/version") == null) {
        return error.UnexpectedRequest;
    }

    if (std.mem.eql(u8, req.method, "GET")) {
        return switch (create_room_key_backup_transport_mode) {
            .missing => .{
                .status = 404,
                .body = try allocator.dupe(u8, "{}"),
            },
            .existing => .{
                .status = 200,
                .body = try allocator.dupe(u8, "{\"version\":\"7\",\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{\"public_key\":\"existing-public-key\"}}"),
            },
            .server_error => .{
                .status = 500,
                .body = try allocator.dupe(u8, "{\"errcode\":\"M_UNKNOWN\",\"error\":\"server unavailable\"}"),
            },
        };
    }

    if (std.mem.eql(u8, req.method, "POST")) {
        create_room_key_backup_post_count += 1;
        const body = req.body orelse return error.MissingRequestBody;
        if (create_room_key_backup_last_post_body) |previous| allocator.free(previous);
        create_room_key_backup_last_post_body = try allocator.dupe(u8, body);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"version\":\"1\"}"),
        };
    }

    return error.UnexpectedRequest;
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
        currentOpsTransport(),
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

const MAX_RECOVERY_BUNDLE_BYTES = 64 * 1024 * 1024;

fn normalizeRecoveryBundleJson(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, source, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidRecoveryBundle;
    if (trimmed[0] == '{' or trimmed[0] == '[') {
        if (trimmed.len > MAX_RECOVERY_BUNDLE_BYTES) return error.InvalidRecoveryBundle;
        return allocator.dupe(u8, trimmed);
    }
    const json_start = std.mem.indexOfScalar(u8, trimmed, '{') orelse return error.InvalidRecoveryBundle;
    const candidate = std.mem.trim(u8, trimmed[json_start..], " \t\r\n");
    if (candidate.len == 0 or candidate.len > MAX_RECOVERY_BUNDLE_BYTES) return error.InvalidRecoveryBundle;
    return allocator.dupe(u8, candidate);
}

fn loadRecoveryBundleSourceJson(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, source, " \t\r\n");
    if (trimmed.len > 0 and (trimmed[0] == '{' or trimmed[0] == '[')) {
        return normalizeRecoveryBundleJson(allocator, trimmed);
    }

    const file_bytes = std_compat.fs.cwd().readFileAlloc(allocator, trimmed, MAX_RECOVERY_BUNDLE_BYTES) catch
        return error.InvalidRecoveryBundle;
    defer allocator.free(file_bytes);
    return normalizeRecoveryBundleJson(allocator, file_bytes);
}

fn loadRecoveryKeyFile(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const key = std_compat.fs.cwd().readFileAlloc(allocator, path, 8 * 1024) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidRecoveryKeyInput,
    };
    defer allocator.free(key);

    const trimmed = std.mem.trim(u8, key, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidRecoveryKeyInput;
    return allocator.dupe(u8, trimmed);
}

fn parseBackupPrivateKeyInput(input: []const u8) ![32]u8 {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidRecoveryKeyInput;

    const decoder = std.base64.standard_no_pad.Decoder;
    const decoded_len = decoder.calcSizeForSlice(trimmed) catch return error.InvalidRecoveryKeyInput;
    if (decoded_len != 32) return error.InvalidRecoveryKeyInput;

    var private_key: [32]u8 = undefined;
    decoder.decode(&private_key, trimmed) catch return error.InvalidRecoveryKeyInput;
    return private_key;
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

fn repairQueryKeysTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) anyerror!client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") == null) {
        return error.UnexpectedRequest;
    }

    const body = req.body orelse return error.MissingRequestBody;
    const has_alice = std.mem.indexOf(u8, body, "@alice:example.com") != null;
    const has_bob = std.mem.indexOf(u8, body, "@bob:example.com") != null;
    const response = if (has_alice and has_bob)
        "{\"device_keys\":{\"@alice:example.com\":{\"CURRENT\":{\"user_id\":\"@alice:example.com\",\"device_id\":\"CURRENT\",\"keys\":{\"curve25519:CURRENT\":\"curve-current\",\"ed25519:CURRENT\":\"sign-current\"}}},\"@bob:example.com\":{\"BOBDEV\":{\"user_id\":\"@bob:example.com\",\"device_id\":\"BOBDEV\",\"keys\":{\"curve25519:BOBDEV\":\"curve-bob\",\"ed25519:BOBDEV\":\"sign-bob\"}}}}}"
    else if (has_alice)
        "{\"device_keys\":{\"@alice:example.com\":{\"CURRENT\":{\"user_id\":\"@alice:example.com\",\"device_id\":\"CURRENT\",\"keys\":{\"curve25519:CURRENT\":\"curve-current\",\"ed25519:CURRENT\":\"sign-current\"}}}}}"
    else if (has_bob)
        "{\"device_keys\":{\"@bob:example.com\":{\"BOBDEV\":{\"user_id\":\"@bob:example.com\",\"device_id\":\"BOBDEV\",\"keys\":{\"curve25519:BOBDEV\":\"curve-bob\",\"ed25519:BOBDEV\":\"sign-bob\"}}}}}"
    else
        return error.UnexpectedUser;

    return .{
        .status = 200,
        .body = try allocator.dupe(u8, response),
    };
}

fn repairRefreshDeviceKeysPartialTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) anyerror!client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") == null) {
        return error.UnexpectedRequest;
    }

    const body = req.body orelse return error.MissingRequestBody;
    if (std.mem.indexOf(u8, body, "@bob:example.com") != null) {
        return .{
            .status = 500,
            .body = try allocator.dupe(u8, "{\"errcode\":\"M_UNKNOWN\",\"error\":\"refresh failure\"}"),
        };
    }
    if (std.mem.indexOf(u8, body, "@alice:example.com") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"device_keys\":{\"@alice:example.com\":{\"CURRENT\":{\"user_id\":\"@alice:example.com\",\"device_id\":\"CURRENT\",\"keys\":{\"curve25519:CURRENT\":\"curve-current\",\"ed25519:CURRENT\":\"sign-current\"}}}}}"),
        };
    }

    return error.UnexpectedUser;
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

test "parseCli rejects legacy sync-status command name" {
    // Regression: Task 3 keeps runtime-status as the only public runtime summary command.
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{"sync-status"}));
}

test "parseCli rejects legacy runtime-health command name" {
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{"runtime-health"}));
}

test "parseCli rejects legacy send-to-device command name" {
    // Regression: Task 3 requires explicit raw/debug naming for low-level device sends.
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{
        "send-to-device",
        "@cloud-bot:hs.example",
        "CLOUDDEV",
        events_mod.EVENT_A2D,
        "{\"msgtype\":\"context.request\",\"content\":{}}",
    }));
}

test "parseCli rejects legacy send-room command name" {
    // Regression: Task 3 removes the legacy room-send alias from the public CLI surface.
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{
        "send-room",
        "!room:hs",
        "m.room.message",
        "{\"body\":\"hello\"}",
    }));
}

test "parseCli parses explicit raw send-to-device variant" {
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

test "parseCli rejects legacy request-config command name" {
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{
        "request-config",
        "Cloud Agent",
        "initial",
    }));
}

test "parseCli rejects legacy runtime-readiness command name" {
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{"runtime-readiness"}));
}

test "parseCli parses runtime-status command" {
    var parsed = try parseCli(std.testing.allocator, &.{"runtime-status"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .runtime_status => {},
        else => return error.UnexpectedCommand,
    }
}

test "parseCli parses restore-secret-storage recovery key file flag" {
    var parsed = try parseCli(std.testing.allocator, &.{
        "repair",
        "restore-secret-storage",
        "--recovery-key-file",
        "/tmp/recovery-key.txt",
        "--json",
    });
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .repair => |repair| switch (repair) {
            .restore_secret_storage => |restore_secret_storage| {
                try std.testing.expectEqualStrings("/tmp/recovery-key.txt", restore_secret_storage.recovery_key_file);
            },
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, parsed.output_mode);
}

test "parseCli parses devices command" {
    var parsed = try parseCli(std.testing.allocator, &.{ "devices", "--json" });
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .devices => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, parsed.output_mode);
}

test "parseCli parses verification-status command" {
    var parsed = try parseCli(std.testing.allocator, &.{"verification-status"});
    defer parsed.deinit(std.testing.allocator);
    switch (parsed.command) {
        .verification_status => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.text, parsed.output_mode);
}

test "parseCli parses to-device and room-state commands" {
    var to_device = try parseCli(std.testing.allocator, &.{
        "to-device",
        "--event-type",
        "m.key.verification.key",
        "--inner-type",
        "m.room_key",
        "--sender",
        "@alice:hs",
        "--transaction-id",
        "txn-1",
        "--json",
    });
    defer to_device.deinit(std.testing.allocator);
    switch (to_device.command) {
        .to_device => |filter| {
            try std.testing.expectEqualStrings("m.key.verification.key", filter.filter.event_type.?);
            try std.testing.expectEqualStrings("m.room_key", filter.filter.inner_type.?);
            try std.testing.expectEqualStrings("@alice:hs", filter.filter.sender.?);
            try std.testing.expectEqualStrings("txn-1", filter.filter.transaction_id.?);
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, to_device.output_mode);

    var room_state = try parseCli(std.testing.allocator, &.{ "room-state", "!room:hs" });
    defer room_state.deinit(std.testing.allocator);
    switch (room_state.command) {
        .room_state => |value| try std.testing.expectEqualStrings("!room:hs", value.room_id),
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.text, room_state.output_mode);

    var account_data = try parseCli(std.testing.allocator, &.{ "account-data", "--json" });
    defer account_data.deinit(std.testing.allocator);
    switch (account_data.command) {
        .account_data => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, account_data.output_mode);
}

test "parseCli parses repair commands" {
    var refresh = try parseCli(std.testing.allocator, &.{ "repair", "refresh-device-keys", "--json" });
    defer refresh.deinit(std.testing.allocator);
    switch (refresh.command) {
        .repair => |repair| switch (repair) {
            .refresh_device_keys => {},
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, refresh.output_mode);

    var reset = try parseCli(std.testing.allocator, &.{ "repair", "reset-olm-session", "sender-key" });
    defer reset.deinit(std.testing.allocator);
    switch (reset.command) {
        .repair => |repair| switch (repair) {
            .reset_olm_session => |value| try std.testing.expectEqualStrings("sender-key", value.sender_key),
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.text, reset.output_mode);

    var rotate = try parseCli(std.testing.allocator, &.{ "repair", "rotate-outbound-session", "!room:hs", "--json" });
    defer rotate.deinit(std.testing.allocator);
    switch (rotate.command) {
        .repair => |repair| switch (repair) {
            .rotate_outbound_session => |value| try std.testing.expectEqualStrings("!room:hs", value.room_id),
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, rotate.output_mode);

    var export_keys = try parseCli(std.testing.allocator, &.{ "repair", "export-keys" });
    defer export_keys.deinit(std.testing.allocator);
    switch (export_keys.command) {
        .repair => |repair| switch (repair) {
            .export_keys => {},
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.text, export_keys.output_mode);

    var create_backup = try parseCli(std.testing.allocator, &.{ "repair", "create-room-key-backup", "--json" });
    defer create_backup.deinit(std.testing.allocator);
    switch (create_backup.command) {
        .repair => |repair| switch (repair) {
            .create_room_key_backup => {},
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, create_backup.output_mode);

    var import_keys = try parseCli(std.testing.allocator, &.{ "repair", "import-keys", "{\"format\":\"nullclaw.matrix.recovery-keys\"}", "--json" });
    defer import_keys.deinit(std.testing.allocator);
    switch (import_keys.command) {
        .repair => |repair| switch (repair) {
            .import_keys => |value| try std.testing.expectEqualStrings("{\"format\":\"nullclaw.matrix.recovery-keys\"}", value.source),
            else => return error.UnexpectedCommand,
        },
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(ops_render_mod.OutputMode.json, import_keys.output_mode);
}

test "parseCli rejects unsupported retry-pending-a2d repair command" {
    try std.testing.expectError(error.UnknownCommand, parseCli(std.testing.allocator, &.{ "repair", "retry-pending-a2d" }));
}

test "repair request-room-key sends one bounded Matrix request" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.saveDeviceKey("@alice:hs.example", "ALICEDEV", "curve-alice", "sign-alice", "{\"device_id\":\"ALICEDEV\"}", false);
        try store.insertRoomEvent(
            "$repair-1",
            "!room:hs.example",
            "@alice:hs.example",
            "m.room.encrypted",
            "{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"session_id\":\"SID1\",\"sender_key\":\"curve-alice\",\"ciphertext\":\"cipher\"}",
            null,
            100,
        );
        try store.recordRoomEventRepairCandidate("$repair-1", "!room:hs.example", "@alice:hs.example", "curve-alice", "SID1");
    }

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

    try run(
        std.testing.allocator,
        &.{ "repair", "request-room-key" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair\trequest-room-key\tok"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "local_state=requested; network_request=sent; bounded=1"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(state.claim_body == null);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/m.room_key_request/") != null);
    try std.testing.expect(state.send_body != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"action\":\"request\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"sender_key\":\"curve-alice\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"requesting_device_id\":\"DEVICE\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"request_id\":\"$repair-1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@alice:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"ALICEDEV\"") != null);

    var store_after_request = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store_after_request.close();
    try std.testing.expectEqual(@as(u32, 1), try countRows(&store_after_request, "SELECT COUNT(*) FROM room_key_repairs WHERE repair_state = 'requested'"));
}

test "repair request-room-key renders json success with bounded Matrix request" {
    // Regression: request-room-key must render a valid JSON success payload after a bounded send.
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.saveDeviceKey("@alice:hs.example", "ALICEDEV", "curve-alice", "sign-alice", "{\"device_id\":\"ALICEDEV\"}", false);
        try store.insertRoomEvent(
            "$repair-json-1",
            "!room:hs.example",
            "@alice:hs.example",
            "m.room.encrypted",
            "{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"session_id\":\"SID1\",\"sender_key\":\"curve-alice\",\"ciphertext\":\"cipher\"}",
            null,
            100,
        );
        try store.recordRoomEventRepairCandidate("$repair-json-1", "!room:hs.example", "@alice:hs.example", "curve-alice", "SID1");
    }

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

    try run(
        std.testing.allocator,
        &.{ "repair", "request-room-key", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |o| o,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("request-room-key", object.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", object.get("status").?.string);
    const request = switch (object.get("request").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expect(request.get("local_state_reserved").?.bool);
    try std.testing.expect(request.get("network_request_sent").?.bool);
    try std.testing.expect(request.get("bounded").?.bool);
    try std.testing.expectEqual(@as(i64, 1), request.get("request_count").?.integer);
    try std.testing.expectEqualStrings("!room:hs.example", request.get("room_id").?.string);
    try std.testing.expectEqualStrings("@alice:hs.example", request.get("sender").?.string);
    try std.testing.expectEqualStrings("curve-alice", request.get("sender_key").?.string);
    try std.testing.expectEqualStrings("ALICEDEV", request.get("target_device_id").?.string);
    try std.testing.expectEqualStrings("SID1", request.get("session_id").?.string);
    try std.testing.expectEqualStrings("$repair-json-1", request.get("event_id").?.string);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(state.claim_body == null);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/m.room_key_request/") != null);
    try std.testing.expect(state.send_body != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"request_id\":\"$repair-json-1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"sender_key\":\"curve-alice\"") != null);
}

test "repair request-room-key reports no-target consistently in text and json mode" {
    var text_stdout: std.ArrayListUnmanaged(u8) = .empty;
    defer text_stdout.deinit(std.testing.allocator);
    var text_stderr: std.ArrayListUnmanaged(u8) = .empty;
    defer text_stderr.deinit(std.testing.allocator);
    var json_stdout: std.ArrayListUnmanaged(u8) = .empty;
    defer json_stdout.deinit(std.testing.allocator);
    var json_stderr: std.ArrayListUnmanaged(u8) = .empty;
    defer json_stderr.deinit(std.testing.allocator);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.insertRoomEvent(
            "$repair-2",
            "!room:hs.example",
            "@alice:hs.example",
            "m.room.encrypted",
            "{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"session_id\":\"SID2\",\"sender_key\":\"curve-alice\",\"ciphertext\":\"cipher\"}",
            null,
            100,
        );
        try store.recordRoomEventRepairCandidate("$repair-2", "!room:hs.example", "@alice:hs.example", "curve-alice", "SID2");
    }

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

    try run(
        std.testing.allocator,
        &.{ "repair", "request-room-key" },
        text_stdout.writer(std.testing.allocator),
        text_stderr.writer(std.testing.allocator),
    );
    try std.testing.expectEqual(@as(usize, 0), text_stderr.items.len);
    try std.testing.expect(std.mem.containsAtLeast(u8, text_stdout.items, 1, "repair\trequest-room-key\tno-target"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_stdout.items, 1, "no matching device key"));
    try std.testing.expect(state.claim_body == null);
    try std.testing.expect(state.send_body == null);

    try run(
        std.testing.allocator,
        &.{ "repair", "request-room-key", "--json" },
        json_stdout.writer(std.testing.allocator),
        json_stderr.writer(std.testing.allocator),
    );
    try std.testing.expectEqual(@as(usize, 0), json_stderr.items.len);
    try std.testing.expect(std.mem.containsAtLeast(u8, json_stdout.items, 1, "\"repair\":\"request-room-key\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, json_stdout.items, 1, "\"status\":\"no-target\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, json_stdout.items, 1, "\"reason\":\"no matching device key"));
    try std.testing.expect(state.send_url == null);
    try std.testing.expect(state.claim_body == null);

    var store_after_runs = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store_after_runs.close();
    try std.testing.expectEqual(@as(u32, 1), try countRows(&store_after_runs, "SELECT COUNT(*) FROM room_key_repairs WHERE repair_state = 'pending'"));
}

test "repair parse errors render json when requested" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.UnknownCommand,
        run(
            std.testing.allocator,
            &.{ "repair", "no-such-command", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"command\":\"repair\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"repair\":\"no-such-command\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"status\":\"error\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"error\":\"UnknownCommand\""));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair malformed arguments render json when requested" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.InvalidArguments,
        run(
            std.testing.allocator,
            &.{ "repair", "reset-olm-session", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"command\":\"repair\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"repair\":\"reset-olm-session\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"status\":\"error\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"error\":\"InvalidArguments\""));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair import-keys unreadable source renders json invalid" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
    };
    defer {
        var creds_copy = creds;
        creds_copy.deinit(std.testing.allocator);
    }
    try unseal_setup.saveCredentials(std.testing.allocator, creds_path, creds);

    const db_path = try matrixDbPath(std.testing.allocator, creds_path);
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try std_compat.fs.cwd().makePath(db_dir);
    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
    }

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

    try std.testing.expectError(
        error.InvalidRecoveryBundle,
        run(
            std.testing.allocator,
            &.{ "repair", "import-keys", "missing-recovery-bundle.json", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"repair\":\"import-keys\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"status\":\"invalid\""));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "\"reason\":\"recovery bundle source unreadable\""));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair import-keys rejects oversized inline json source" {
    // Regression: inline recovery bundle sources must honor the same 64 MiB cap as file-backed input.
    var source = try std.testing.allocator.alloc(u8, MAX_RECOVERY_BUNDLE_BYTES + 1);
    defer std.testing.allocator.free(source);
    @memset(source, 'a');
    source[0] = '{';

    try std.testing.expectError(
        error.InvalidRecoveryBundle,
        loadRecoveryBundleSourceJson(std.testing.allocator, source),
    );
}

test "repair import-keys json clears recovery-needed status after successful restore" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);

    var matrix_client = client_mod.MatrixClient.init(
        std.testing.allocator,
        creds.homeserver,
        creds.access_token,
        creds.device_id,
        currentOpsTransport(),
    );
    defer matrix_client.deinit();

    var key_manager = try key_manager_mod.KeyManager.init(
        std.testing.allocator,
        &store,
        &matrix_client,
        creds.device_id,
        "example.com",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    var bundle_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer bundle_buf.deinit(std.testing.allocator);
    _ = try store.writeRecoveryKeyBundleJson(bundle_buf.writer(std.testing.allocator), std.testing.allocator);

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
        &.{ "repair", "import-keys", bundle_buf.items, "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const summary = switch (root.get("summary").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const transfer = switch (root.get("transfer").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("import-keys", root.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", root.get("status").?.string);
    try std.testing.expect(summary.get("has_olm_account").?.bool);
    try std.testing.expectEqual(@as(u32, 0), @as(u32, @intCast(summary.get("olm_session_count").?.integer)));
    try std.testing.expect(transfer.get("local_state_persisted").?.bool);
    try std.testing.expect(!transfer.get("network_request_sent").?.bool);
    try std.testing.expect(!transfer.get("partial_success").?.bool);
    try std.testing.expect(!root.get("recovery_needed").?.bool);
    try std.testing.expect(switch (root.get("recovery_reason").?) {
        .null => true,
        else => false,
    });
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(
        std.testing.allocator,
        &.{ "repair", "import-keys", bundle_buf.items },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair\timport-keys\tok"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "transfer.local_state_persisted\ttrue"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "transfer.network_request_sent\tfalse"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "transfer.partial_success\tfalse"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "recovery_needed\tfalse"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "recovery_reason\t<none>"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair restore-secret-storage json reports failure outcomes explicitly" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    if (std.fs.path.dirname(db_path)) |db_dir| {
        try std_compat.fs.cwd().makePath(db_dir);
    }

    const recovery_key_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "recovery-key.txt" });
    defer std.testing.allocator.free(recovery_key_path);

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

    var raw_key: [32]u8 = undefined;
    for (&raw_key, 0..) |*byte, index| {
        byte.* = @intCast(index + 1);
    }

    const recovery_key = try buildRecoveryKeyForTest(std.testing.allocator, raw_key);
    defer std.testing.allocator.free(recovery_key);

    {
        var file = try std_compat.fs.cwd().createFile(recovery_key_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll(recovery_key);
        var file_buf: [32]u8 = undefined;
        var file_writer = file.writer(&file_buf);
        try file_writer.interface.writeByte('\n');
        try file_writer.interface.flush();
    }

    ops_test_transport = restoreSecretStorageTransport;
    defer ops_test_transport = null;

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    restore_transport_mode = .unavailable;
    try run(
        std.testing.allocator,
        &.{ "repair", "restore-secret-storage", "--recovery-key-file", recovery_key_path, "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    {
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
        defer parsed.deinit();
        const unavailable_root = switch (parsed.value) {
            .object => |object| object,
            else => return error.ExpectedJsonObject,
        };
        const unavailable_restore = switch (unavailable_root.get("restore").?) {
            .object => |object| object,
            else => return error.ExpectedJsonObject,
        };
        try std.testing.expectEqualStrings("restore-secret-storage", unavailable_root.get("repair").?.string);
        try std.testing.expectEqualStrings("invalid-key", unavailable_root.get("status").?.string);
        try std.testing.expect(!unavailable_restore.get("remote_trust_updated").?.bool);
        try std.testing.expect(!unavailable_restore.get("local_state_persisted").?.bool);
        try std.testing.expect(!unavailable_restore.get("recovery_needed_cleared").?.bool);
        try std.testing.expect(!unavailable_restore.get("partial_success").?.bool);
        try std.testing.expect(switch (unavailable_restore.get("reason").?) {
            .null => false,
            else => true,
        });
        try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    }

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    restore_transport_mode = .incomplete;
    const key_info_body = try buildSecretStorageKeyInfoBodyForTest(std.testing.allocator, raw_key);
    defer std.testing.allocator.free(key_info_body);
    restore_transport_key_info_body_override = key_info_body;
    defer restore_transport_key_info_body_override = null;
    try run(
        std.testing.allocator,
        &.{ "repair", "restore-secret-storage", "--recovery-key-file", recovery_key_path, "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    {
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
        defer parsed.deinit();
        const incomplete_root = switch (parsed.value) {
            .object => |object| object,
            else => return error.ExpectedJsonObject,
        };
        const incomplete_restore = switch (incomplete_root.get("restore").?) {
            .object => |object| object,
            else => return error.ExpectedJsonObject,
        };
        try std.testing.expectEqualStrings("restore-secret-storage", incomplete_root.get("repair").?.string);
        try std.testing.expectEqualStrings("invalid-key", incomplete_root.get("status").?.string);
        try std.testing.expect(!incomplete_restore.get("remote_trust_updated").?.bool);
        try std.testing.expect(!incomplete_restore.get("local_state_persisted").?.bool);
        try std.testing.expect(!incomplete_restore.get("recovery_needed_cleared").?.bool);
        try std.testing.expect(!incomplete_restore.get("partial_success").?.bool);
        try std.testing.expect(switch (incomplete_restore.get("reason").?) {
            .null => false,
            else => true,
        });
        try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    }
}

test "repair restore-room-key-backup json imports backup session and retries repair" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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

    const recovery_key_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "backup-private-key.txt" });
    defer std.testing.allocator.free(recovery_key_path);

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

    const backup_private_key = [_]u8{9} ** 32;
    const backup_public_key = try room_key_backup_mod.deriveBackupPublicKeyBase64(std.testing.allocator, backup_private_key);
    defer std.testing.allocator.free(backup_public_key);

    const backup_private_key_b64 = blk: {
        const encoder = std.base64.standard_no_pad.Encoder;
        const out = try std.testing.allocator.alloc(u8, encoder.calcSize(backup_private_key.len));
        errdefer std.testing.allocator.free(out);
        _ = encoder.encode(out, &backup_private_key);
        break :blk out;
    };
    defer std.testing.allocator.free(backup_private_key_b64);

    const secret_storage_raw_key = [_]u8{7} ** 32;
    const recovery_key = try buildRecoveryKeyForTest(std.testing.allocator, secret_storage_raw_key);
    defer std.testing.allocator.free(recovery_key);

    {
        var file = try std_compat.fs.cwd().createFile(recovery_key_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll(recovery_key);
        try file.writeAll("\n");
    }

    const plaintext = "{\"msgtype\":\"m.text\",\"body\":\"restored from backup\"}";
    var outbound = try megolm_mod.MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);
    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);
    const ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    const backup_payload = try room_key_backup_mod.buildKeyBackupDataJson(std.testing.allocator, .{
        .backup_public_key = backup_public_key,
        .room_id = "!room:example.com",
        .session_id = session_id,
        .session_key = session_key,
        .sender_key = "curve-alice",
        .sender_signing_key = "sign-alice",
        .first_message_index = 0,
        .is_verified = false,
        .forwarded_count = 0,
    });
    defer std.testing.allocator.free(backup_payload);

    const invalid_session_payload = try room_key_backup_mod.buildKeyBackupDataJson(std.testing.allocator, .{
        .backup_public_key = backup_public_key,
        .room_id = "!room:example.com",
        .session_id = "invalid-session",
        .session_key = "not-a-megolm-session-key",
        .sender_key = "curve-alice",
        .sender_signing_key = "sign-alice",
        .first_message_index = 0,
        .is_verified = false,
        .forwarded_count = 0,
    });
    defer std.testing.allocator.free(invalid_session_payload);

    const version_body = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"version\":\"7\",\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{{\"public_key\":\"{s}\"}}}}",
        .{backup_public_key},
    );
    defer std.testing.allocator.free(version_body);

    const keys_body = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"rooms\":{{\"!room:example.com\":{{\"sessions\":{{\"{s}\":{s},\"invalid-session\":{s}}}}}}}}}",
        .{ session_id, backup_payload, invalid_session_payload },
    );
    defer std.testing.allocator.free(keys_body);

    const key_info_body = try buildSecretStorageKeyInfoBodyForTest(std.testing.allocator, secret_storage_raw_key);
    defer std.testing.allocator.free(key_info_body);
    const secret_body = try buildSsssEncryptedSecretBodyForTest(
        std.testing.allocator,
        secret_storage_raw_key,
        "m.megolm_backup.v1",
        backup_private_key_b64,
    );
    defer std.testing.allocator.free(secret_body);

    {
        var store = try openStoreForCredentials(std.testing.allocator, creds_path);
        defer store.close();
        try store.insertRoomEvent("$event1", "!room:example.com", "@alice:example.com", "m.room.encrypted", ciphertext, null, 100);
        try store.recordRoomEventRepairCandidate("$event1", "!room:example.com", "@alice:example.com", "curve-alice", session_id);
        try std.testing.expectEqual(@as(u32, 1), try countRows(&store, "SELECT COUNT(*) FROM room_key_repairs WHERE repair_state = 'pending'"));
    }

    restore_room_key_backup_version_body = version_body;
    restore_room_key_backup_keys_body = keys_body;
    restore_transport_mode = .incomplete;
    restore_transport_key_info_body_override = key_info_body;
    restore_transport_secret_body_override = secret_body;
    ops_test_transport = restoreRoomKeyBackupWithSecretStorageTransport;
    defer {
        restore_room_key_backup_version_body = null;
        restore_room_key_backup_keys_body = null;
        restore_transport_key_info_body_override = null;
        restore_transport_secret_body_override = null;
        ops_test_transport = null;
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "restore-room-key-backup", "--recovery-key-file", recovery_key_path, "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("restore-room-key-backup", root.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", root.get("status").?.string);
    try std.testing.expectEqual(@as(i64, 2), root.get("downloaded_sessions").?.integer);
    try std.testing.expectEqual(@as(i64, 1), root.get("skipped_sessions").?.integer);
    try std.testing.expectEqual(@as(i64, 1), root.get("imported_sessions").?.integer);
    try std.testing.expectEqual(@as(i64, 1), root.get("repaired_events").?.integer);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    {
        var store = try openStoreForCredentials(std.testing.allocator, creds_path);
        defer store.close();
        try std.testing.expectEqual(@as(u32, 0), try countRows(&store, "SELECT COUNT(*) FROM room_key_repairs"));

        const status = try store.loadRoomKeyBackupStatus(std.testing.allocator);
        defer status.deinit(std.testing.allocator);
        try std.testing.expect(status.enabled);
        try std.testing.expect(status.trusted);
        try std.testing.expectEqualStrings("7", status.version.?);
        try std.testing.expectEqualStrings(backup_public_key, status.public_key.?);
        try std.testing.expect(status.last_error == null);
    }
}

test "repair restore-room-key-backup json rejects mismatched recovery key without overwriting backup status" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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

    const recovery_key_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "backup-private-key.txt" });
    defer std.testing.allocator.free(recovery_key_path);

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

    const active_backup_private_key = [_]u8{9} ** 32;
    const mismatched_backup_private_key = [_]u8{8} ** 32;
    const active_backup_public_key = try room_key_backup_mod.deriveBackupPublicKeyBase64(std.testing.allocator, active_backup_private_key);
    defer std.testing.allocator.free(active_backup_public_key);

    const mismatched_backup_private_key_b64 = blk: {
        const encoder = std.base64.standard_no_pad.Encoder;
        const out = try std.testing.allocator.alloc(u8, encoder.calcSize(mismatched_backup_private_key.len));
        errdefer std.testing.allocator.free(out);
        _ = encoder.encode(out, &mismatched_backup_private_key);
        break :blk out;
    };
    defer std.testing.allocator.free(mismatched_backup_private_key_b64);

    {
        var file = try std_compat.fs.cwd().createFile(recovery_key_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll(mismatched_backup_private_key_b64);
        try file.writeAll("\n");
    }

    const version_body = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"version\":\"7\",\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{{\"public_key\":\"{s}\"}}}}",
        .{active_backup_public_key},
    );
    defer std.testing.allocator.free(version_body);

    restore_room_key_backup_version_body = version_body;
    restore_room_key_backup_keys_body = "{}";
    ops_test_transport = restoreRoomKeyBackupTransport;
    defer {
        restore_room_key_backup_version_body = null;
        restore_room_key_backup_keys_body = null;
        ops_test_transport = null;
    }

    {
        var store = try openStoreForCredentials(std.testing.allocator, creds_path);
        defer store.close();
        try store.recordRoomKeyBackupStatus(.{
            .version = "old-version",
            .public_key = "old-public-key",
            .trusted = false,
            .enabled = false,
            .last_error = "existing-failure",
        });
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.InvalidRecoveryKeyInput,
        run(
            std.testing.allocator,
            &.{ "repair", "restore-room-key-backup", "--recovery-key-file", recovery_key_path, "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("restore-room-key-backup", root.get("repair").?.string);
    try std.testing.expectEqualStrings("invalid", root.get("status").?.string);
    try std.testing.expect(std.mem.indexOf(u8, root.get("reason").?.string, "does not derive the active backup public key") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    {
        var store = try openStoreForCredentials(std.testing.allocator, creds_path);
        defer store.close();
        const status = try store.loadRoomKeyBackupStatus(std.testing.allocator);
        defer status.deinit(std.testing.allocator);

        try std.testing.expectEqualStrings("old-version", status.version.?);
        try std.testing.expectEqualStrings("old-public-key", status.public_key.?);
        try std.testing.expect(!status.trusted);
        try std.testing.expect(!status.enabled);
        try std.testing.expectEqualStrings("existing-failure", status.last_error.?);
    }
}

test "repair create-room-key-backup creates matrix backup version" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    const expected_recovery_key_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "room-key-backup-private-key.raw-base64" });
    defer std.testing.allocator.free(expected_recovery_key_path);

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

    create_room_key_backup_transport_mode = .missing;
    create_room_key_backup_post_count = 0;
    ops_test_transport = createRoomKeyBackupTransport;
    defer {
        ops_test_transport = null;
        create_room_key_backup_post_count = 0;
        if (create_room_key_backup_last_post_body) |body| {
            std.testing.allocator.free(body);
            create_room_key_backup_last_post_body = null;
        }
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "create-room-key-backup", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("create-room-key-backup", root.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", root.get("status").?.string);
    try std.testing.expectEqualStrings("1", root.get("version").?.string);
    try std.testing.expect(root.get("public_key").?.string.len > 0);
    try std.testing.expect(root.get("recovery_key") == null);
    try std.testing.expectEqualStrings(
        "raw-base64-no-pad-32-byte-backup-private-key",
        root.get("recovery_key_format").?.string,
    );
    try std.testing.expectEqualStrings(expected_recovery_key_path, root.get("recovery_key_path").?.string);
    try std.testing.expect(root.get("local_state_persisted").?.bool);
    try std.testing.expect(root.get("local_state_error").? == .null);
    try std.testing.expectEqual(@as(u32, 1), create_room_key_backup_post_count);
    try std.testing.expect(create_room_key_backup_last_post_body != null);
    try std.testing.expect(std.mem.indexOf(u8, create_room_key_backup_last_post_body.?, "\"public_key\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, create_room_key_backup_last_post_body.?, root.get("recovery_key_path").?.string) == null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    const recovery_key_file = try std_compat.fs.cwd().openFile(expected_recovery_key_path, .{});
    defer recovery_key_file.close();
    const recovery_key = try recovery_key_file.readToEndAlloc(std.testing.allocator, 128);
    defer std.testing.allocator.free(recovery_key);
    try std.testing.expectEqual(@as(usize, 43), recovery_key.len);
    if (builtin.os.tag != .windows) {
        const stat = try std_compat.fs.cwd().statFile(expected_recovery_key_path);
        try std.testing.expectEqual(@as(std.fs.File.Mode, 0o600), stat.mode & 0o777);
    }

    {
        var store = try openStoreForCredentials(std.testing.allocator, creds_path);
        defer store.close();
        const status = try store.loadRoomKeyBackupStatus(std.testing.allocator);
        defer status.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("1", status.version.?);
        try std.testing.expectEqualStrings(root.get("public_key").?.string, status.public_key.?);
        try std.testing.expect(status.trusted);
        try std.testing.expect(status.enabled);
        try std.testing.expect(status.last_error == null);
    }
}

test "repair create-room-key-backup omits recovery key when local persistence fails" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    const expected_recovery_key_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "room-key-backup-private-key.raw-base64" });
    defer std.testing.allocator.free(expected_recovery_key_path);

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

    try std_compat.fs.cwd().makePath(expected_recovery_key_path);

    create_room_key_backup_transport_mode = .missing;
    create_room_key_backup_post_count = 0;
    ops_test_transport = createRoomKeyBackupTransport;
    defer {
        ops_test_transport = null;
        create_room_key_backup_post_count = 0;
        if (create_room_key_backup_last_post_body) |body| {
            std.testing.allocator.free(body);
            create_room_key_backup_last_post_body = null;
        }
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.IsDir,
        run(
            std.testing.allocator,
            &.{ "repair", "create-room-key-backup", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );

    try std.testing.expectEqual(@as(usize, 0), stdout_buf.items.len);
    try std.testing.expectEqual(@as(u32, 0), create_room_key_backup_post_count);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair create-room-key-backup does not post when backup exists" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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

    create_room_key_backup_transport_mode = .existing;
    create_room_key_backup_post_count = 0;
    ops_test_transport = createRoomKeyBackupTransport;
    defer {
        ops_test_transport = null;
        create_room_key_backup_transport_mode = .missing;
        create_room_key_backup_post_count = 0;
        if (create_room_key_backup_last_post_body) |body| {
            std.testing.allocator.free(body);
            create_room_key_backup_last_post_body = null;
        }
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "create-room-key-backup", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("create-room-key-backup", root.get("repair").?.string);
    try std.testing.expectEqualStrings("no-target", root.get("status").?.string);
    try std.testing.expectEqual(@as(u32, 0), create_room_key_backup_post_count);
    try std.testing.expect(create_room_key_backup_last_post_body == null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair create-room-key-backup does not post when version probe fails non-404" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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

    create_room_key_backup_transport_mode = .server_error;
    create_room_key_backup_post_count = 0;
    ops_test_transport = createRoomKeyBackupTransport;
    defer {
        ops_test_transport = null;
        create_room_key_backup_transport_mode = .missing;
        create_room_key_backup_post_count = 0;
        if (create_room_key_backup_last_post_body) |body| {
            std.testing.allocator.free(body);
            create_room_key_backup_last_post_body = null;
        }
    }

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.RoomKeyBackupVersionRequestFailed,
        run(
            std.testing.allocator,
            &.{ "repair", "create-room-key-backup", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );

    try std.testing.expectEqual(@as(u32, 0), create_room_key_backup_post_count);
    try std.testing.expect(create_room_key_backup_last_post_body == null);
    try std.testing.expectEqual(@as(usize, 0), stdout_buf.items.len);
}

test "repair restore-secret-storage render exposes partial success fields explicitly" {
    const allocator = std.testing.allocator;

    const result = device_verification_mod.DeviceVerification.SecretStorageRestoreResult{
        .status = .incomplete,
        .reason = try allocator.dupe(u8, "remote upload succeeded but local verification persistence failed"),
        .remote_trust_updated = true,
        .local_state_persisted = false,
        .recovery_marker_cleared = false,
    };
    defer result.deinit(allocator);

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(allocator);

    try renderSecretStorageRestoreResult(stdout_buf.writer(allocator), .{ .restore_secret_storage = .{ .recovery_key_file = "/tmp/recovery-key.txt" } }, .json, result);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const restore = switch (root.get("restore").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("restore-secret-storage", root.get("repair").?.string);
    try std.testing.expectEqualStrings("incomplete", root.get("status").?.string);
    try std.testing.expect(restore.get("remote_trust_updated").?.bool);
    try std.testing.expect(!restore.get("local_state_persisted").?.bool);
    try std.testing.expect(!restore.get("recovery_needed_cleared").?.bool);
    try std.testing.expect(restore.get("partial_success").?.bool);
    try std.testing.expectEqualStrings(
        "remote upload succeeded but local verification persistence failed",
        restore.get("reason").?.string,
    );

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(allocator);
    try renderSecretStorageRestoreResult(text_buf.writer(allocator), .{ .restore_secret_storage = .{ .recovery_key_file = "/tmp/recovery-key.txt" } }, .text, result);
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "repair\trestore-secret-storage\tincomplete"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "restore.remote_trust_updated\ttrue"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "restore.local_state_persisted\tfalse"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "restore.recovery_needed_cleared\tfalse"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "restore.partial_success\ttrue"));
    try std.testing.expect(std.mem.containsAtLeast(u8, text_buf.items, 1, "restore.reason\tremote upload succeeded but local verification persistence failed"));
}

test "repair refresh-device-keys json reports partial failure explicitly" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
        .device_id = try std.testing.allocator.dupe(u8, "CURRENT"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.upsertRoom("!ops:example.com", "Ops", null);
    try store.upsertRoomMember("!ops:example.com", "@alice:example.com", "join", null);
    try store.upsertRoomMember("!ops:example.com", "@bob:example.com", "join", null);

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

    ops_test_transport = repairRefreshDeviceKeysPartialTransport;
    defer ops_test_transport = null;

    try std.testing.expectError(
        error.RefreshDeviceKeysFailed,
        run(
            std.testing.allocator,
            &.{ "repair", "refresh-device-keys", "--json" },
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const refresh = switch (root.get("refresh").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("refresh-device-keys", root.get("repair").?.string);
    try std.testing.expectEqualStrings("partial-failure", root.get("status").?.string);
    try std.testing.expectEqual(@as(i64, 2), refresh.get("target_count").?.integer);
    try std.testing.expectEqual(@as(i64, 1), refresh.get("success_count").?.integer);
    try std.testing.expectEqual(@as(i64, 1), refresh.get("failure_count").?.integer);
    try std.testing.expect(refresh.get("partial_success").?.bool);
    try std.testing.expect(refresh.get("error_name").?.string.len > 0);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair export-keys renders operator summary and nested bundle payload in text and json" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.saveOlmAccount("olm-pickle", "curve-account", "sign-account");
    try store.saveOlmSession("SID1", "curve-alice", "olm-session-pickle");
    try store.stagePendingOlmSession("PSID1", "curve-pending", "pending-pickle");
    try store.saveMegolmInbound("INBOUND1", "!room:hs", "curve-inbound", "sign-inbound", "megolm-inbound-pickle", 7, true);
    try store.saveMegolmOutbound("!room:hs", "OUTBOUND1", "megolm-outbound-pickle", 9, 1_234, false, 100, 604_800_000);
    try store.saveDeviceKey("@alice:example.com", "ALICEDEV", "curve-alice-dev", "sign-alice-dev", "{\"device_id\":\"ALICEDEV\"}", false);
    try store.recordVerificationSuccess("@alice:example.com", "ALICEDEV", .{
        .last_verified_method = "recovery_key",
        .last_verified_at_ms = 55_000,
        .ssss_default_key_present = true,
        .recovery_key_path_available = true,
    });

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

    var text_stdout: std.ArrayListUnmanaged(u8) = .empty;
    defer text_stdout.deinit(std.testing.allocator);
    var text_stderr: std.ArrayListUnmanaged(u8) = .empty;
    defer text_stderr.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "export-keys" },
        text_stdout.writer(std.testing.allocator),
        text_stderr.writer(std.testing.allocator),
    );
    try std.testing.expect(std.mem.startsWith(u8, text_stdout.items, "{\"format\":\"nullclaw.matrix.recovery-keys\""));
    try std.testing.expect(std.mem.indexOf(u8, text_stdout.items, "repair\texport-keys\tok") == null);
    try std.testing.expectEqual(@as(usize, 0), text_stderr.items.len);

    var import_stdout: std.ArrayListUnmanaged(u8) = .empty;
    defer import_stdout.deinit(std.testing.allocator);
    var import_stderr: std.ArrayListUnmanaged(u8) = .empty;
    defer import_stderr.deinit(std.testing.allocator);
    try run(
        std.testing.allocator,
        &.{ "repair", "import-keys", text_stdout.items, "--json" },
        import_stdout.writer(std.testing.allocator),
        import_stderr.writer(std.testing.allocator),
    );
    const import_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, import_stdout.items, .{});
    defer import_parsed.deinit();
    const import_root = switch (import_parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("import-keys", import_root.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", import_root.get("status").?.string);
    try std.testing.expectEqual(@as(usize, 0), import_stderr.items.len);

    var json_stdout: std.ArrayListUnmanaged(u8) = .empty;
    defer json_stdout.deinit(std.testing.allocator);
    var json_stderr: std.ArrayListUnmanaged(u8) = .empty;
    defer json_stderr.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "export-keys", "--json" },
        json_stdout.writer(std.testing.allocator),
        json_stderr.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json_stdout.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const summary = switch (root.get("summary").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const export_result = switch (root.get("export").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const bundle = switch (root.get("bundle").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("export-keys", root.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", root.get("status").?.string);
    try std.testing.expect(summary.get("has_olm_account").?.bool);
    try std.testing.expect(export_result.get("local_state_written").?.bool);
    try std.testing.expect(!export_result.get("network_request_sent").?.bool);
    try std.testing.expect(!export_result.get("partial_success").?.bool);
    try std.testing.expectEqualStrings("nullclaw.matrix.recovery-keys", bundle.get("format").?.string);
    try std.testing.expectEqual(@as(i64, 1), bundle.get("version").?.integer);
    try std.testing.expectEqual(@as(usize, 0), json_stderr.items.len);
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
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Repair commands:"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair refresh-device-keys refreshes the current profile user plus joined-room members only"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair request-room-key reserves the oldest eligible repair candidate locally, then sends one Matrix room-key request, or reports no-target"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair export-keys writes a deterministic local recovery bundle to stdout; no Matrix request is sent"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair create-room-key-backup creates a server-side room-key backup only when none exists and stores the raw 32-byte backup private key locally with owner-only permissions"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair import-keys <bundle-json-or-path> restores a bounded local recovery bundle and updates local recovery state"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair restore-secret-storage --recovery-key-file <path> restores cross-signing state from secret storage when available and may be partial"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair restore-room-key-backup --recovery-key-file <path> downloads server-side room-key backup using a raw backup private key or Matrix recovery key with m.megolm_backup.v1 in secret storage"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair reset-olm-session and repair rotate-outbound-session are idempotent and may no-op if nothing matches"));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "retry-pending-a2d") == null);
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair refresh-device-keys [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair export-keys [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair create-room-key-backup [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair import-keys <bundle-json-or-path> [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair restore-secret-storage --recovery-key-file <path> [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops repair restore-room-key-backup --recovery-key-file <path> [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops devices [--json]"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops verification-status [--json]"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops help flag prints grouped help without error" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{"--help"}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Read commands:"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Messaging commands:"));
}

// Regression: read commands must stay store-only and should not depend on the
// MatrixClient or sync daemon control flow.
test "ops read commands render persisted state through runtime read surface" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "matrix.db" });
    defer std.testing.allocator.free(db_path);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
    try store.upsertRoom("!beta:hs", null, null);
    try store.upsertRoomLifecycle("!gamma:hs", "invite", "Gamma", null);
    try store.upsertRoomLifecycle("!delta:hs", "leave", null, null);
    try store.upsertRoomMember("!alpha:hs", "@alice:hs", "join", "Alice");
    try store.upsertRoomState("!gamma:hs", "m.room.member", "@alice:hs", "{\"membership\":\"invite\"}");
    try store.upsertRoomState("!delta:hs", "m.room.member", "@alice:hs", "{\"membership\":\"leave\"}");
    try store.insertRoomEvent(
        "$ev1",
        "!alpha:hs",
        "@alice:hs",
        "m.room.message",
        "{\"body\":\"hello\"}",
        null,
        100,
    );

    const rooms = try runtime_read_mod.listRooms(&store, std.testing.allocator);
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
    const invited_state = try runtime_read_mod.readRoomState(&store, std.testing.allocator, "!gamma:hs");
    defer {
        for (invited_state) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(invited_state);
    }
    const left_state = try runtime_read_mod.readRoomState(&store, std.testing.allocator, "!delta:hs");
    defer {
        for (left_state) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(left_state);
    }

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(std.testing.allocator);
    {
        const writer = buffer.writer(std.testing.allocator);
        try ops_render_mod.renderRoomSummaries(writer, rooms, .text);
        try ops_render_mod.renderMemberSummaries(writer, members, .text);
        try ops_render_mod.renderHistoryEvents(writer, events, .text);
        try ops_render_mod.renderRoomStateSummaries(writer, invited_state, .text);
        try ops_render_mod.renderRoomStateSummaries(writer, left_state, .text);
    }

    const expected =
        "!alpha:hs\tjoin\tAlpha\tm.megolm.v1.aes-sha2\n" ++
        "!beta:hs\tjoin\t<none>\t<none>\n" ++
        "!gamma:hs\tinvite\tGamma\t<none>\n" ++
        "!delta:hs\tleave\t<none>\t<none>\n" ++
        "@alice:hs\tjoin\tAlice\n" ++
        "100\t$ev1\t@alice:hs\thello\t<none>\t<none>\t0\t<none>\t<none>\t<never>\n" ++
        "!gamma:hs\tinvite\tm.room.member\t@alice:hs\t{\"membership\":\"invite\"}\n" ++
        "!delta:hs\tleave\tm.room.member\t@alice:hs\t{\"membership\":\"leave\"}\n";
    try std.testing.expectEqualStrings(expected, buffer.items);
}

test "ops devices and verification-status json render persisted local state" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
        .device_id = try std.testing.allocator.dupe(u8, "CURRENT"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.saveDeviceKey(creds.user_id, "CURRENT", "curve-current", "sign-current", "{\"device_id\":\"CURRENT\"}", false);
    try store.saveDeviceKey(creds.user_id, "REMOTE", "curve-remote", "sign-remote", "{\"device_id\":\"REMOTE\"}", false);
    try store.recordVerificationSuccess(creds.user_id, "CURRENT", .{
        .last_verified_method = "recovery_key",
        .last_verified_at_ms = 123456789,
        .ssss_default_key_present = true,
        .recovery_key_path_available = true,
    });
    try store.upsertAccountData("", "m.direct", "{\"@alice:example.com\":[\"!ops:example.com\"]}");
    try store.upsertAccountData("!ops:example.com", "m.tag", "{\"tags\":{\"work\":{\"order\":0.5}}}");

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

    try run(std.testing.allocator, &.{ "devices", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));
    const devices_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer devices_parsed.deinit();
    const devices_array = switch (devices_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), devices_array.items.len);
    const first_device = switch (devices_array.items[0]) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("CURRENT", first_device.get("device_id").?.string);
    try std.testing.expectEqualStrings("@alice:example.com", first_device.get("user_id").?.string);
    try std.testing.expect(first_device.get("verified").?.bool);
    try std.testing.expect(first_device.get("is_current_device").?.bool);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(std.testing.allocator, &.{ "verification-status", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));
    const status_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer status_parsed.deinit();
    const status_object = switch (status_parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expect(status_object.get("current_device_is_cross_signed").?.bool);
    try std.testing.expect(status_object.get("ssss_default_key_present").?.bool);
    try std.testing.expect(status_object.get("recovery_key_path_available").?.bool);
    try std.testing.expectEqualStrings("recovery_key", status_object.get("last_verification_method").?.string);
    try std.testing.expectEqual(@as(i64, 123456789), status_object.get("last_verified_at_ms").?.integer);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(std.testing.allocator, &.{ "account-data", "--json" }, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));
    const account_data_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer account_data_parsed.deinit();
    const account_data_array = switch (account_data_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), account_data_array.items.len);
    const account_row = switch (account_data_array.items[0]) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("account", account_row.get("scope").?.string);
    try std.testing.expect(account_row.get("room_id").? == .null);
    const room_row = switch (account_data_array.items[1]) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("room", room_row.get("scope").?.string);
    try std.testing.expectEqualStrings("!ops:example.com", room_row.get("room_id").?.string);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair refresh-device-keys refreshes joined member device keys" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
        .device_id = try std.testing.allocator.dupe(u8, "CURRENT"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.upsertRoom("!ops:example.com", "Ops", null);
        try store.upsertRoomMember("!ops:example.com", "@alice:example.com", "join", null);
        try store.upsertRoomMember("!ops:example.com", "@bob:example.com", "join", null);
    }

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

    ops_test_transport = repairQueryKeysTransport;
    defer ops_test_transport = null;

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(
        std.testing.allocator,
        &.{ "repair", "refresh-device-keys", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const repair_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer repair_parsed.deinit();
    const repair_object = switch (repair_parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("refresh-device-keys", repair_object.get("repair").?.string);
    try std.testing.expectEqualStrings("ok", repair_object.get("status").?.string);
    const refresh = switch (repair_object.get("refresh").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("current-profile+joined-room-members", refresh.get("scope").?.string);
    try std.testing.expectEqual(@as(i64, 2), refresh.get("target_count").?.integer);
    try std.testing.expectEqual(@as(i64, 2), refresh.get("success_count").?.integer);
    try std.testing.expectEqual(@as(i64, 0), refresh.get("failure_count").?.integer);
    try std.testing.expect(!refresh.get("partial_success").?.bool);
    try std.testing.expect(refresh.get("local_state_persisted").?.bool);
    try std.testing.expect(refresh.get("network_request_sent").?.bool);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    var verify_store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer verify_store.close();
    const current_device = try verify_store.loadDeviceKey(std.testing.allocator, "@alice:example.com", "CURRENT");
    try std.testing.expect(current_device != null);
    if (current_device) |device| device.deinit(std.testing.allocator);
    const bob_device = try verify_store.loadDeviceKey(std.testing.allocator, "@bob:example.com", "BOBDEV");
    try std.testing.expect(bob_device != null);
    if (bob_device) |device| device.deinit(std.testing.allocator);
    const failure = try verify_store.loadDeviceKeyRefreshFailure(std.testing.allocator);
    defer failure.deinit(std.testing.allocator);
    try std.testing.expect(failure.last_failed_at_ms == null);
}

test "repair rotate-outbound-session clears stored outbound session" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
        .device_id = try std.testing.allocator.dupe(u8, "CURRENT"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    {
        var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try store.saveMegolmOutbound("!ops:example.com", "SID1", "pickle", 0, 1_000, false, 100, 10_000);
    }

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
        &.{ "repair", "rotate-outbound-session", "!ops:example.com" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "repair\trotate-outbound-session\tok\tidempotent"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    var verify_store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer verify_store.close();
    try std.testing.expect((try verify_store.loadMegolmOutbound(std.testing.allocator, "!ops:example.com")) == null);
}

test "ops rooms json renders normalized room summaries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
    try store.upsertRoomLifecycle("!beta:hs", "invite", null, null);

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
        "[{\"room_id\":\"!alpha:hs\",\"lifecycle_state\":\"join\",\"name\":\"Alpha\",\"encryption_algorithm\":\"m.megolm.v1.aes-sha2\"},{\"room_id\":\"!beta:hs\",\"lifecycle_state\":\"invite\",\"name\":null,\"encryption_algorithm\":null}]\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(std.testing.allocator, &.{"rooms"}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expectEqualStrings(
        "!alpha:hs\tjoin\tAlpha\tm.megolm.v1.aes-sha2\n" ++
            "!beta:hs\tinvite\t<none>\t<none>\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops history json renders multi-event history array" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.insertRoomEvent(
        "$ev1",
        "!alpha:hs",
        "@alice:hs",
        "m.room.encrypted",
        "{\"ciphertext\":\"encrypted\"}",
        "{\"body\":\"hello\",\"msgtype\":\"m.text\",\"m.relates_to\":{\"m.in_reply_to\":{\"event_id\":\"$root\"}}}",
        100,
    );
    try store.insertRoomReceipt("!alpha:hs", "$ev1", "@bob:hs", "m.read", 1234, 1235);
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
            const relation_summary = switch (object.get("relation_summary").?) {
                .object => |value| value,
                else => return error.ExpectedJsonObject,
            };
            const receipt_summary = switch (object.get("receipt_summary").?) {
                .object => |value| value,
                else => return error.ExpectedJsonObject,
            };
            try std.testing.expectEqualStrings("reply", relation_summary.get("kind").?.string);
            try std.testing.expectEqualStrings("$root", relation_summary.get("related_event_id").?.string);
            try std.testing.expectEqual(@as(i64, 1), receipt_summary.get("receipt_count").?.integer);
            try std.testing.expectEqualStrings("@bob:hs", receipt_summary.get("latest_user_id").?.string);
            try std.testing.expectEqualStrings("m.read", receipt_summary.get("latest_receipt_type").?.string);
            try std.testing.expectEqual(@as(i64, 1234), receipt_summary.get("latest_receipt_ts").?.integer);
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
    const verification_status = try ops_models_mod.buildVerificationStatus(std.testing.allocator, .{
        .current_device_is_cross_signed = true,
        .ssss_default_key_present = true,
        .recovery_key_path_available = false,
        .last_verification_method = "recovery_key",
        .last_verified_at_ms = 1_500,
    });
    errdefer verification_status.deinit(std.testing.allocator);

    const failure_status = try ops_models_mod.buildMatrixRuntimeDeviceKeyRefreshFailureStatus(std.testing.allocator, .{
        .last_failed_at_ms = 9_876_543,
        .user_id = "@bob:example.com",
        .error_name = "TestRefreshFailure",
        .error_message = "refreshDeviceKeysForUser failed",
    });
    errdefer failure_status.deinit(std.testing.allocator);

    const confidence_status = try ops_models_mod.buildMatrixRuntimeConfidenceStatus(std.testing.allocator, .{
        .sync_token_snapshot = "s-sync-status",
        .last_successful_sync_at_ms = 1_000,
        .last_sync_failure_at_ms = 750,
        .last_sync_failure_error_name = "TestTransientSyncFailure",
        .last_sync_failure_error_message = "syncOnce: TestTransientSyncFailure",
        .consecutive_sync_failures = 2,
        .last_recovery_at_ms = 900,
        .daemon_start_at_ms = 800,
        .continuity_generation = 3,
    });
    errdefer confidence_status.deinit(std.testing.allocator);

    const sync_token = try std.testing.allocator.dupe(u8, "s-sync-status");
    errdefer std.testing.allocator.free(sync_token);

    const status = ops_models_mod.buildRuntimeStatus(
        .{
            .sync_token = sync_token,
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
        .{
            .verification_status = verification_status,
            .recovery_status = .{
                .recovery_needed = false,
                .recovery_reason = null,
            },
            .room_key_backup_status = .{
                .version = null,
                .public_key = null,
                .trusted = false,
                .enabled = false,
                .last_error = null,
            },
            .confidence = confidence_status,
            .pending_undecryptable_room_events = 2,
            .pending_to_device_key_events = 1,
            .device_key_refresh_failure = failure_status,
            .room_key_activity = .{
                .last_import_at_ms = 111,
                .last_request_at_ms = 222,
                .last_withheld_at_ms = 333,
            },
        },
    );
    defer status.deinit(std.testing.allocator);

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(std.testing.allocator);
    const writer = buffer.writer(std.testing.allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, .json);

    try std.testing.expectEqualStrings(
        "{\"sync_status\":{\"sync_token\":\"s-sync-status\",\"last_successful_sync_at_ms\":1000,\"freshness_age_ms\":500},\"readiness\":{\"state\":\"ready\",\"freshness_state\":\"fresh\",\"health\":{\"state\":\"healthy\",\"last_sync_success_at\":1000,\"last_sync_failure_at\":null,\"consecutive_sync_failures\":0,\"failure_error_name\":null,\"failure_error_message\":null}},\"operator_status\":{\"verification_status\":{\"current_device_is_cross_signed\":true,\"ssss_default_key_present\":true,\"recovery_key_path_available\":false,\"last_verification_method\":\"recovery_key\",\"last_verified_at_ms\":1500},\"recovery_status\":{\"recovery_needed\":false,\"recovery_reason\":null},\"room_key_backup_status\":{\"enabled\":false,\"trusted\":false,\"version\":null,\"public_key\":null,\"last_error\":null},\"confidence\":{\"sync_token_snapshot\":\"s-sync-status\",\"last_successful_sync_at_ms\":1000,\"last_sync_failure_at_ms\":750,\"last_sync_failure_error_name\":\"TestTransientSyncFailure\",\"last_sync_failure_error_message\":\"syncOnce: TestTransientSyncFailure\",\"consecutive_sync_failures\":2,\"last_recovery_at_ms\":900,\"daemon_start_at_ms\":800,\"continuity_generation\":3},\"pending_undecryptable_room_events\":2,\"pending_to_device_key_events\":1,\"device_key_refresh_failure\":{\"last_failed_at_ms\":9876543,\"user_id\":\"@bob:example.com\",\"error_name\":\"TestRefreshFailure\",\"error_message\":\"refreshDeviceKeysForUser failed\"},\"room_key_activity\":{\"last_import_at_ms\":111,\"last_request_at_ms\":222,\"last_withheld_at_ms\":333},\"receipt_status\":{\"receipt_count\":0,\"latest_room_id\":null,\"latest_event_id\":null,\"latest_user_id\":null,\"latest_receipt_type\":null,\"latest_receipt_ts\":null}}}\n",
        buffer.items,
    );
}

test "ops runtime-status command renders consolidated runtime state as json" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.saveOlmAccount("olm-pickle", "curve-account", "sign-account");
    try store.saveDeviceKey("@alice:example.com", "DEVTEST", "curve-a", "sign-a", "{\"device_id\":\"DEVTEST\"}", false);
    try store.recordVerificationSuccess("@alice:example.com", "DEVTEST", .{
        .last_verified_method = "recovery_key",
        .last_verified_at_ms = 2_000,
        .ssss_default_key_present = true,
        .recovery_key_path_available = false,
    });
    try store.recordRuntimeStartup();
    try store.recordSyncFailure("TestTransientSyncFailure", "syncOnce: TestTransientSyncFailure");
    try store.recordDeviceKeyRefreshFailure("@bob:example.com", "TestRefreshFailure", "refreshDeviceKeysForUser failed");
    try store.recordRoomKeyImport();
    try store.recordRoomKeyRequest();
    try store.recordRoomKeyWithheld();
    try store.insertRoomEvent("$room-event", "!room:hs", "@alice:example.com", "m.room.encrypted", "{\"ciphertext\":\"secret\"}", null, 123);
    try store.insertRoomReceipt("!room:hs", "$room-event", "@bob:example.com", "m.read", 2_500, 2_501);
    try store.insertInboxToDeviceEvent("m.key.verification.key", "m.room_key", "@alice:example.com", "{\"type\":\"m.room_key\"}", null, "sync-1", 1, "txn-1");
    const recent_sync_ms = std_compat.time.milliTimestamp();
    try store.recordSuccessfulSyncAt("s-sync-status", recent_sync_ms);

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

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const sync_status = switch (root.get("sync_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const readiness = switch (root.get("readiness").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const operator = switch (root.get("operator_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const verification = switch (operator.get("verification_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const recovery_status = switch (operator.get("recovery_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const failure = switch (operator.get("device_key_refresh_failure").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const room_key_activity = switch (operator.get("room_key_activity").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const receipt_status = switch (operator.get("receipt_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expectEqualStrings("s-sync-status", sync_status.get("sync_token").?.string);
    try std.testing.expectEqual(recent_sync_ms, sync_status.get("last_successful_sync_at_ms").?.integer);
    try std.testing.expectEqualStrings("ready", readiness.get("state").?.string);
    try std.testing.expect(verification.get("current_device_is_cross_signed").?.bool);
    const confidence = switch (operator.get("confidence").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqual(@as(i64, 1), operator.get("pending_undecryptable_room_events").?.integer);
    try std.testing.expectEqual(@as(i64, 1), operator.get("pending_to_device_key_events").?.integer);
    try std.testing.expectEqualStrings("s-sync-status", confidence.get("sync_token_snapshot").?.string);
    try std.testing.expectEqual(recent_sync_ms, confidence.get("last_successful_sync_at_ms").?.integer);
    try std.testing.expectEqual(recent_sync_ms, confidence.get("last_recovery_at_ms").?.integer);
    const daemon_start_at_ms = confidence.get("daemon_start_at_ms").?.integer;
    try std.testing.expect(daemon_start_at_ms > 0);
    try std.testing.expect(daemon_start_at_ms <= recent_sync_ms);
    try std.testing.expectEqual(@as(i64, 1), confidence.get("continuity_generation").?.integer);
    try std.testing.expect(!recovery_status.get("recovery_needed").?.bool);
    try std.testing.expect(switch (recovery_status.get("recovery_reason").?) {
        .null => true,
        else => false,
    });
    try std.testing.expect(switch (confidence.get("last_sync_failure_at_ms").?) {
        .null => true,
        else => false,
    });
    try std.testing.expect(switch (confidence.get("last_sync_failure_error_name").?) {
        .null => true,
        else => false,
    });
    try std.testing.expect(switch (confidence.get("last_sync_failure_error_message").?) {
        .null => true,
        else => false,
    });
    try std.testing.expectEqual(@as(i64, 0), confidence.get("consecutive_sync_failures").?.integer);
    try std.testing.expectEqualStrings("@bob:example.com", failure.get("user_id").?.string);
    try std.testing.expect(failure.get("last_failed_at_ms").?.integer > 0);
    try std.testing.expect(room_key_activity.get("last_import_at_ms").?.integer > 0);
    try std.testing.expect(room_key_activity.get("last_request_at_ms").?.integer > 0);
    try std.testing.expect(room_key_activity.get("last_withheld_at_ms").?.integer > 0);
    try std.testing.expectEqual(@as(i64, 1), receipt_status.get("receipt_count").?.integer);
    try std.testing.expectEqualStrings("!room:hs", receipt_status.get("latest_room_id").?.string);
    try std.testing.expectEqualStrings("$room-event", receipt_status.get("latest_event_id").?.string);
    try std.testing.expectEqualStrings("@bob:example.com", receipt_status.get("latest_user_id").?.string);
    try std.testing.expectEqualStrings("m.read", receipt_status.get("latest_receipt_type").?.string);
    try std.testing.expectEqual(@as(i64, 2_500), receipt_status.get("latest_receipt_ts").?.integer);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops runtime-status json surfaces recovery-needed after missing olm account startup" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);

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

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const operator = switch (root.get("operator_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const recovery_status = switch (operator.get("recovery_status").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };

    try std.testing.expect(recovery_status.get("recovery_needed").?.bool);
    try std.testing.expectEqualStrings("missing olm account", recovery_status.get("recovery_reason").?.string);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops removed command prints usage and returns unknown command" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try std.testing.expectError(
        error.UnknownCommand,
        run(
            std.testing.allocator,
            &.{"runtime-readiness"},
            stdout_buf.writer(std.testing.allocator),
            stderr_buf.writer(std.testing.allocator),
        ),
    );
    try std.testing.expectEqual(@as(usize, 0), stdout_buf.items.len);
    try std.testing.expect(std.mem.startsWith(u8, stderr_buf.items, "Usage:\n"));
}

test "ops runtime-status command accepts writer interface pointers from entry wiring" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.recordSuccessfulSyncAt("s-sync-status", std_compat.time.milliTimestamp());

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
    // Regression: ops.run must compile and work with in-memory writers used by tests.
    try run(
        std.testing.allocator,
        &.{"runtime-status"},
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );
    try std.testing.expect(stdout_buf.items.len != 0);
}

test "openStoreForCredentials creates the profile-scoped Matrix store on first access" {
    const allocator = std.testing.allocator;
    try std.testing.expect(build_options.enable_sqlite);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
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
    try std.testing.expectError(error.FileNotFound, std_compat.fs.cwd().openDir(profile_db_dir, .{}));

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

const CaptureState = struct {
    allocator: std.mem.Allocator,
    query_body: ?[]u8 = null,
    claim_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,
    create_room_request_count: usize = 0,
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

fn seedCaptureStateRemoteKeys(
    allocator: std.mem.Allocator,
    state: *CaptureState,
    user_id: []const u8,
    device_id: []const u8,
) !void {
    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);

    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);

    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.print(
            "{{\"device_keys\":{{{f}:{{{f}:{{\"user_id\":{f},\"device_id\":{f},\"keys\":{{\"curve25519:{s}\":{f},\"ed25519:{s}\":\"sign-remote\"}}}}}}}}}}",
            .{
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                device_id,
                std.json.fmt(remote_curve25519, .{}),
                device_id,
            },
        );
    }
    if (state.query_response_body) |value| allocator.free(value);
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.print(
            "{{\"one_time_keys\":{{{f}:{{{f}:{{\"signed_curve25519:AAAA\":{{\"key\":{f}}}}}}}}}}}",
            .{
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                std.json.fmt(remote_one_time_key, .{}),
            },
        );
    }
    if (state.claim_response_body) |value| allocator.free(value);
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);
}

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

    if (std.mem.indexOf(u8, req.url, "/createRoom") != null) {
        state.create_room_request_count += 1;
        if (state.send_url) |value| allocator.free(value);
        if (state.send_body) |value| allocator.free(value);
        state.send_url = try allocator.dupe(u8, req.url);
        state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"room_id\":\"!created-dm:hs.example\"}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/rooms/") != null and std.mem.endsWith(u8, req.url, "/members")) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"chunk":[
                \\  {"state_key":"@local:hs.example","content":{"membership":"join"}},
                \\  {"state_key":"@target:hs.example","content":{"membership":"join"}}
                \\]}
            ),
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

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/m.room_key_request/") != null) {
        if (state.send_url) |value| allocator.free(value);
        if (state.send_body) |value| allocator.free(value);
        state.send_url = try allocator.dupe(u8, req.url);
        state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/io.unseal.a2d/") != null) {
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

test "sendRoomEvent uses semantic room message path" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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

    const result = try sendRoomMessage(
        std.testing.allocator,
        "@local:hs.example",
        &key_manager,
        "!ops-room:hs.example",
        "hello",
        &.{ "@alice:hs.example", "@bob:hs.example" },
        "$reply-event",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/rooms/%21ops-room%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"msgtype\":\"m.text\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"formatted_body\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"m.mentions\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"m.relates_to\"") != null);
    try std.testing.expectEqualStrings("!ops-room:hs.example", result.destination);
    try std.testing.expectEqualStrings("m.room.message", result.event_type);
    try std.testing.expect(result.event_id != null);
    try std.testing.expect(result.transaction_id != null);
}

test "ops chat command returns resolved room information as json" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.upsertRoom("!dm-room:hs.example", null, null);
    try store.upsertRoomMember("!dm-room:hs.example", "@local:hs.example", "join", null);
    try store.upsertRoomMember("!dm-room:hs.example", "@target:hs.example", "join", null);
    try seedCaptureStateRemoteKeys(std.testing.allocator, &state, "@target:hs.example", "TARGETDEV");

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
        &.{ "chat", "--user", "@target:hs.example", "--message", "hello", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    const route = switch (root.get("direct_message_route").?) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("!dm-room:hs.example", root.get("destination").?.string);
    try std.testing.expectEqualStrings("direct_message", root.get("route_kind").?.string);
    try std.testing.expectEqualStrings("existing", root.get("direct_message_resolution").?.string);
    try std.testing.expectEqualStrings("!dm-room:hs.example", route.get("room_id").?.string);
    try std.testing.expectEqualStrings("existing", route.get("resolution").?.string);
    try std.testing.expect(route.get("last_confirmed_at_ms").?.integer > 0);
    try std.testing.expectEqualStrings("@target:hs.example", root.get("target_user_id").?.string);
    try std.testing.expectEqualStrings("m.room.message", root.get("event_type").?.string);
    try std.testing.expectEqualStrings("$event", root.get("event_id").?.string);
    try std.testing.expect(root.get("transaction_id").?.string.len > 0);
    // Regression: direct-message route output must stay on the current machine-consumable states only.
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"repaired\"") == null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops send result json omits confirmation timestamp when route persistence is unconfirmed" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    const result = ops_models_mod.SendResult{
        .destination = try std.testing.allocator.dupe(u8, "!dm-room:hs.example"),
        .event_type = try std.testing.allocator.dupe(u8, "m.room.message"),
        .route_kind = .direct_message,
        .direct_message_resolution = .created,
        .direct_message_route = .{
            .resolution = .created,
            .last_confirmed_at_ms = null,
        },
        .target_user_id = try std.testing.allocator.dupe(u8, "@target:hs.example"),
        .event_id = try std.testing.allocator.dupe(u8, "$event"),
        .transaction_id = try std.testing.allocator.dupe(u8, "txn-1"),
    };
    defer result.deinit(std.testing.allocator);

    try renderSendResult(stdout_buf.writer(std.testing.allocator), result, .json);

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"direct_message_route\":{\"room_id\":\"!dm-room:hs.example\",\"resolution\":\"created\",\"last_confirmed_at_ms\":null}") != null);
}

test "ops send command renders event id in text mode" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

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
        &.{ "send", "--room", "!ops-room:hs.example", "--message", "hello" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings("$event\n", stdout_buf.items);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/rooms/%21ops-room%3Ahs.example/send/m.room.message/") != null);
}

test "ops send command renders structured result in json mode" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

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
        &.{ "send", "--room", "!ops-room:hs.example", "--message", "hello", "--mention", "@alice:hs.example", "--reply-to", "$reply", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"destination\":\"!ops-room:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"route_kind\":\"room\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"direct_message_resolution\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"direct_message_route\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"target_user_id\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"event_type\":\"m.room.message\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"event_id\":\"$event\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"transaction_id\":") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"m.mentions\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"m.relates_to\"") != null);
}

test "ops chat command creates dm and renders event id in text mode" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;
    ops_test_transport = captureTransport;
    defer ops_test_transport = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);

    const previous_home = std.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;

    const creds = unseal_setup.Credentials{
        .homeserver = try std.testing.allocator.dupe(u8, "https://hs.example"),
        .access_token = try std.testing.allocator.dupe(u8, "token"),
        .device_id = try std.testing.allocator.dupe(u8, "DEVICE"),
        .user_id = try std.testing.allocator.dupe(u8, "@local:hs.example"),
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
    try std_compat.fs.cwd().makePath(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.upsertRoomMember("!group-room:hs.example", "@local:hs.example", "join", null);
    try store.upsertRoomMember("!group-room:hs.example", "@someone-else:hs.example", "join", null);
    try seedCaptureStateRemoteKeys(std.testing.allocator, &state, "@target:hs.example", "TARGETDEV");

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

    // Regression: chat must create a DM when no existing direct room can be resolved.
    try run(
        std.testing.allocator,
        &.{ "chat", "--user", "@target:hs.example", "--message", "hello" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings("$event\n", stdout_buf.items);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expectEqual(@as(usize, 1), state.create_room_request_count);
    try std.testing.expect(state.send_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "created-dm") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/rooms/%21created-dm%3Ahs.example/send/m.room.message/") != null);
}

test "requestConfigForSelectedAgent targets selected Matrix user id" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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
    if (state.query_response_body) |value| std.testing.allocator.free(value);
    state.query_response_body = try query_response.toOwnedSlice(std.testing.allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(std.testing.allocator);
    {
        const writer = claim_response.writer(std.testing.allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    if (state.claim_response_body) |value| std.testing.allocator.free(value);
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
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/io.unseal.a2d/") != null);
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
    if (state.query_response_body) |value| std.testing.allocator.free(value);
    state.query_response_body = try query_response.toOwnedSlice(std.testing.allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(std.testing.allocator);
    {
        const writer = claim_response.writer(std.testing.allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    if (state.claim_response_body) |value| std.testing.allocator.free(value);
    state.claim_response_body = try claim_response.toOwnedSlice(std.testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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
    try std.testing.expect(std.mem.indexOf(u8, state.send_url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"CLOUDDEV\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"ciphertext\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"manual\"") == null);
}
