const std = @import("std");
const std_compat = @import("compat");

const credentials_mod = @import("../credentials.zig");
const store_mod = @import("../matrix/store.zig");
const ops_models_mod = @import("ops_models.zig");
const ops_render_mod = @import("ops_render.zig");
const runtime_read_mod = @import("read.zig");
const c = @cImport({
    @cInclude("stdlib.h");
});

pub const OutputMode = ops_render_mod.OutputMode;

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
};

pub const ParsedCli = struct {
    command: Command,
    output_mode: OutputMode = .text,
};

fn parseOutputModeArgs(args: []const []const u8) struct {
    args: []const []const u8,
    output_mode: OutputMode,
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

pub fn parseCli(args: []const []const u8) !ParsedCli {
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

    return error.UnknownCommand;
}

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn expectObjectValue(value: std.json.Value) !std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => error.ExpectedJsonObject,
    };
}

fn expectStringValue(value: std.json.Value) ![]const u8 {
    return switch (value) {
        .string => |string| string,
        else => error.ExpectedJsonString,
    };
}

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

pub fn matrixDbPath(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) ![]u8 {
    const dir = std.fs.path.dirname(credentials_path) orelse ".";

    const homeserver_component = try encodePathComponentHex(allocator, homeserver);
    defer allocator.free(homeserver_component);
    const user_id_component = try encodePathComponentHex(allocator, user_id);
    defer allocator.free(user_id_component);
    const device_id_component = try encodePathComponentHex(allocator, device_id);
    defer allocator.free(device_id_component);

    const profile_dir = try std.fs.path.join(
        allocator,
        &.{ dir, "matrix", homeserver_component, user_id_component, device_id_component },
    );
    defer allocator.free(profile_dir);

    return std.fs.path.join(allocator, &.{ profile_dir, "matrix.db" });
}

fn absolutePathExists(path: []const u8) bool {
    std_compat.fs.accessAbsolute(path, .{}) catch return false;
    return true;
}

fn makePathAbsoluteAware(path: []const u8) !void {
    if (path.len == 0) return;
    if (std.fs.path.isAbsolute(path)) {
        if (absolutePathExists(path)) return;
        const parent = std.fs.path.dirname(path) orelse return;
        if (!std.mem.eql(u8, parent, path)) try makePathAbsoluteAware(parent);
        std_compat.fs.makeDirAbsolute(path) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        return;
    }

    try std_compat.fs.cwd().makePath(path);
}

fn loadCredentials(allocator: std.mem.Allocator, credentials_path: []const u8) !?credentials_mod.Credentials {
    const raw = std_compat.fs.cwd().readFileAlloc(allocator, credentials_path, 64 * 1024) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer allocator.free(raw);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, raw, .{});
    defer parsed.deinit();

    const root = try expectObjectValue(parsed.value);
    const homeserver = try expectStringValue(root.get("homeserver") orelse return error.MissingCredentialsField);
    const access_token = try expectStringValue(root.get("access_token") orelse return error.MissingCredentialsField);
    const device_id = try expectStringValue(root.get("device_id") orelse return error.MissingCredentialsField);
    const user_id = try expectStringValue(root.get("user_id") orelse return error.MissingCredentialsField);

    return .{
        .homeserver = try allocator.dupe(u8, homeserver),
        .access_token = try allocator.dupe(u8, access_token),
        .device_id = try allocator.dupe(u8, device_id),
        .user_id = try allocator.dupe(u8, user_id),
    };
}

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std_compat.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.MissingHome,
        else => return err,
    };
    defer allocator.free(home);
    return std.fs.path.join(allocator, &.{ home, ".config/nullclaw/credentials.json" });
}

fn openStoreForCredentials(allocator: std.mem.Allocator, creds_path: []const u8) !store_mod.MatrixStore {
    var creds = (try loadCredentials(allocator, creds_path)) orelse return error.MissingCredentials;
    defer creds.deinit(allocator);

    const db_path = try matrixDbPath(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer allocator.free(db_path);
    if (std.fs.path.dirname(db_path)) |db_dir| {
        try makePathAbsoluteAware(db_dir);
    }
    var store = try store_mod.MatrixStore.open(allocator, db_path);
    errdefer store.close();
    try store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
    try store.reconcileRecoveryModeState();
    return store;
}

pub fn renderRoomsForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rooms = try runtime_read_mod.listRooms(&store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try ops_render_mod.renderRoomSummaries(writer, rooms, mode);
}

pub fn renderMembersForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    room_id: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rows = try runtime_read_mod.listRoomMembers(&store, allocator, room_id);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }
    try ops_render_mod.renderMemberSummaries(writer, rows, mode);
}

pub fn renderHistoryForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    room_id: []const u8,
    limit: u32,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const events = try runtime_read_mod.readNormalizedRoomHistory(&store, allocator, room_id, limit);
    defer {
        for (events) |*event| event.deinit(allocator);
        allocator.free(events);
    }
    try ops_render_mod.renderHistoryEvents(writer, events, mode);
}

pub fn renderRuntimeStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readRuntimeStatus(&store, allocator, std_compat.time.milliTimestamp());
    defer status.deinit(allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, mode);
}

pub fn renderDevicesForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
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

pub fn renderVerificationStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readVerificationStatus(&store, allocator);
    defer status.deinit(allocator);

    try ops_render_mod.renderVerificationStatus(writer, status, mode);
}

pub fn renderToDeviceForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    filter: store_mod.ToDeviceInboxFilter,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rows = try runtime_read_mod.listToDeviceEvents(&store, allocator, filter);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try ops_render_mod.renderToDeviceSummaries(writer, rows, mode);
}

pub fn renderRoomStateForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    room_id: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rows = try runtime_read_mod.readRoomState(&store, allocator, room_id);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try ops_render_mod.renderRoomStateSummaries(writer, rows, mode);
}

pub fn renderAccountDataForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rows = try runtime_read_mod.listAccountData(&store, allocator);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try ops_render_mod.renderAccountDataSummaries(writer, rows, mode);
}

pub fn printUsage(writer: anytype) !void {
    const out = writer;
    try out.writeAll(
        \\Usage:
        \\  unseal ops rooms [--json]
        \\  unseal ops account-data [--json]
        \\  unseal ops runtime-status [--json]
        \\  unseal ops devices [--json]
        \\  unseal ops verification-status [--json]
        \\  unseal ops to-device [--event-type <type>] [--inner-type <type>] [--sender <user-id>] [--transaction-id <txn>] [--json]
        \\  unseal ops room-state <room-id> [--json]
        \\  unseal ops members <room-id> [--json]
        \\  unseal ops history <room-id> [limit] [--json]
        \\
    );
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        const out = stdout;
        try printUsage(out);
        return;
    }

    const out = stdout;
    const err_writer = stderr;
    const parsed = parseCli(args) catch |parse_err| {
        try printUsage(err_writer);
        return parse_err;
    };

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    switch (parsed.command) {
        .rooms => try renderRoomsForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .account_data => try renderAccountDataForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .runtime_status => try renderRuntimeStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .devices => try renderDevicesForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .verification_status => try renderVerificationStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .to_device => |to_device| try renderToDeviceForCredentialsPath(allocator, creds_path, to_device.filter, out, parsed.output_mode),
        .room_state => |room_state| try renderRoomStateForCredentialsPath(allocator, creds_path, room_state.room_id, out, parsed.output_mode),
        .members => |members| try renderMembersForCredentialsPath(allocator, creds_path, members.room_id, out, parsed.output_mode),
        .history => |history| try renderHistoryForCredentialsPath(allocator, creds_path, history.room_id, history.limit, out, parsed.output_mode),
    }
}

test "ops runtime-status parser accepts json flag" {
    const parsed = try parseCli(&.{ "runtime-status", "--json" });
    switch (parsed.command) {
        .runtime_status => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.json, parsed.output_mode);
}

test "ops runtime-status bootstraps profile store from credentials-only home" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const home_dir = try std.fs.path.join(allocator, &.{ root, "home" });
    defer allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "nullclaw" });
    defer allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ config_dir, "credentials.json" });
    defer allocator.free(creds_path);
    {
        const file = try std_compat.fs.cwd().createFile(creds_path, .{});
        defer file.close();
        try file.writeAll("{\"homeserver\":\"https://example.com\",\"access_token\":\"token\",\"device_id\":\"DEVICE\",\"user_id\":\"@alice:hs\"}");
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

    const db_path = try matrixDbPath(allocator, "https://example.com", "@alice:hs", "DEVICE", creds_path);
    defer allocator.free(db_path);
    try std.testing.expect(!absolutePathExists(db_path));

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(allocator);

    try run(allocator, &.{ "runtime-status", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));

    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    try std.testing.expect(absolutePathExists(db_path));

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value == .object);
    try std.testing.expect(parsed.value.object.get("sync_status") != null);
    try std.testing.expect(parsed.value.object.get("readiness") != null);
}

test "ops parser rejects legacy sync-status command name" {
    try std.testing.expectError(error.UnknownCommand, parseCli(&.{"sync-status"}));
}

test "ops parser accepts devices and verification-status commands" {
    const devices = try parseCli(&.{ "devices", "--json" });
    switch (devices.command) {
        .devices => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.json, devices.output_mode);

    const verification_status = try parseCli(&.{"verification-status"});
    switch (verification_status.command) {
        .verification_status => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.text, verification_status.output_mode);

    const to_device = try parseCli(&.{ "to-device", "--sender", "@alice:hs", "--json" });
    switch (to_device.command) {
        .to_device => |value| try std.testing.expectEqualStrings("@alice:hs", value.filter.sender.?),
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.json, to_device.output_mode);

    const room_state = try parseCli(&.{ "room-state", "!room:hs" });
    switch (room_state.command) {
        .room_state => |value| try std.testing.expectEqualStrings("!room:hs", value.room_id),
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.text, room_state.output_mode);

    const account_data = try parseCli(&.{ "account-data", "--json" });
    switch (account_data.command) {
        .account_data => {},
        else => return error.UnexpectedCommand,
    }
    try std.testing.expectEqual(OutputMode.json, account_data.output_mode);
}

test "ops devices and verification-status commands render persisted local state" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const home_dir = try std.fs.path.join(allocator, &.{ root, "home" });
    defer allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "nullclaw" });
    defer allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ config_dir, "credentials.json" });
    defer allocator.free(creds_path);
    {
        const file = try std_compat.fs.cwd().createFile(creds_path, .{});
        defer file.close();
        try file.writeAll("{\"homeserver\":\"https://example.com\",\"access_token\":\"token\",\"device_id\":\"CURRENT\",\"user_id\":\"@alice:example.com\"}");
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

    const db_path = try matrixDbPath(allocator, "https://example.com", "@alice:example.com", "CURRENT", creds_path);
    defer allocator.free(db_path);
    if (std.fs.path.dirname(db_path)) |dir| try std_compat.fs.cwd().makePath(dir);

    var store = try store_mod.MatrixStore.open(allocator, db_path);
    defer store.close();
    try store.recordProfileScope("https://example.com", "@alice:example.com", "CURRENT");
    try store.saveDeviceKey("@alice:example.com", "CURRENT", "curve-current", "sign-current", "{\"device_id\":\"CURRENT\"}", true);
    try store.saveDeviceKey("@alice:example.com", "REMOTE", "curve-remote", "sign-remote", "{\"device_id\":\"REMOTE\"}", false);
    try store.recordVerificationSuccess("@alice:example.com", "CURRENT", .{
        .last_verified_method = "emoji",
        .last_verified_at_ms = 1_234_567,
        .ssss_default_key_present = true,
        .recovery_key_path_available = false,
    });
    try store.upsertRoomLifecycle("!join:example.com", "join", "Join Room", "m.megolm.v1.aes-sha2");
    try store.upsertRoomLifecycle("!invite:example.com", "invite", "Invite Room", null);
    try store.upsertRoomLifecycle("!leave:example.com", "leave", null, null);
    try store.upsertRoomState("!leave:example.com", "m.room.member", "@alice:example.com", "{\"membership\":\"leave\"}");
    try store.upsertAccountData("", "m.direct", "{\"@alice:example.com\":[\"!join:example.com\"]}");
    try store.upsertAccountData("!ops:example.com", "m.tag", "{\"tags\":{\"work\":{\"order\":0.5}}}");

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(allocator);

    try run(allocator, &.{ "devices", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const devices_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer devices_parsed.deinit();
    const devices_array = switch (devices_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), devices_array.items.len);
    try std.testing.expectEqualStrings("CURRENT", devices_array.items[0].object.get("device_id").?.string);
    try std.testing.expect(devices_array.items[0].object.get("is_current_device").?.bool);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{ "verification-status", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const status_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer status_parsed.deinit();
    const status_object = switch (status_parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expect(status_object.get("current_device_is_cross_signed").?.bool);
    try std.testing.expect(status_object.get("ssss_default_key_present").?.bool);
    try std.testing.expect(!status_object.get("recovery_key_path_available").?.bool);
    try std.testing.expectEqualStrings("emoji", status_object.get("last_verification_method").?.string);
    try std.testing.expectEqual(@as(i64, 1_234_567), status_object.get("last_verified_at_ms").?.integer);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();
    try run(allocator, &.{ "rooms", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const rooms_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer rooms_parsed.deinit();
    const rooms_array = switch (rooms_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 3), rooms_array.items.len);
    try std.testing.expectEqualStrings("!join:example.com", rooms_array.items[0].object.get("room_id").?.string);
    try std.testing.expectEqualStrings("join", rooms_array.items[0].object.get("lifecycle_state").?.string);
    try std.testing.expectEqualStrings("!invite:example.com", rooms_array.items[1].object.get("room_id").?.string);
    try std.testing.expectEqualStrings("invite", rooms_array.items[1].object.get("lifecycle_state").?.string);
    try std.testing.expectEqualStrings("!leave:example.com", rooms_array.items[2].object.get("room_id").?.string);
    try std.testing.expectEqualStrings("leave", rooms_array.items[2].object.get("lifecycle_state").?.string);

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .inner_type = "m.room_key",
        .sender = "@alice:example.com",
        .content_json = "{\"ciphertext\":\"abc\"}",
        .decrypted_json = "{\"type\":\"m.room_key\"}",
        .sync_batch = "sync-1",
        .sync_batch_index = 1,
        .transaction_id = "txn-1",
    });
    try store.upsertRoomLifecycle("!ops:example.com", "leave", "Ops", null);
    try store.upsertRoomState("!ops:example.com", "m.room.encryption", "", "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}");

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();
    try run(allocator, &.{ "to-device", "--inner-type", "m.room_key", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const to_device_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer to_device_parsed.deinit();
    const to_device_array = switch (to_device_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 1), to_device_array.items.len);
    try std.testing.expectEqualStrings("m.room_key", to_device_array.items[0].object.get("inner_type").?.string);
    try std.testing.expect(to_device_array.items[0].object.get("has_decrypted_payload").?.bool);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();
    try run(allocator, &.{ "room-state", "!ops:example.com", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const room_state_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer room_state_parsed.deinit();
    const room_state_array = switch (room_state_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 1), room_state_array.items.len);
    try std.testing.expectEqualStrings("m.room.encryption", room_state_array.items[0].object.get("event_type").?.string);
    try std.testing.expectEqualStrings("leave", room_state_array.items[0].object.get("lifecycle_state").?.string);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();
    try run(allocator, &.{ "account-data", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const account_data_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer account_data_parsed.deinit();
    const account_data_array = switch (account_data_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), account_data_array.items.len);
    var saw_account = false;
    var saw_room = false;
    for (account_data_array.items) |item| {
        const row = switch (item) {
            .object => |value| value,
            else => return error.ExpectedJsonObject,
        };
        const scope = row.get("scope").?.string;
        if (std.mem.eql(u8, scope, "account")) {
            saw_account = true;
            try std.testing.expect(row.get("room_id").? == .null);
            try std.testing.expectEqualStrings("m.direct", row.get("event_type").?.string);
        } else if (std.mem.eql(u8, scope, "room")) {
            saw_room = true;
            try std.testing.expectEqualStrings("!ops:example.com", row.get("room_id").?.string);
            try std.testing.expectEqualStrings("m.tag", row.get("event_type").?.string);
        } else {
            return error.UnexpectedScope;
        }
    }
    try std.testing.expect(saw_account);
    try std.testing.expect(saw_room);
}

test "ops surface read-only projections stay local and complete" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const home_dir = try std.fs.path.join(allocator, &.{ root, "home" });
    defer allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "nullclaw" });
    defer allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ config_dir, "credentials.json" });
    defer allocator.free(creds_path);
    {
        const file = try std_compat.fs.cwd().createFile(creds_path, .{});
        defer file.close();
        try file.writeAll("{\"homeserver\":\"https://example.com\",\"access_token\":\"token\",\"device_id\":\"DEVICE\",\"user_id\":\"@alice:hs\"}");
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

    const db_path = try matrixDbPath(allocator, "https://example.com", "@alice:hs", "DEVICE", creds_path);
    defer allocator.free(db_path);
    if (std.fs.path.dirname(db_path)) |dir| try std_compat.fs.cwd().makePath(dir);

    var store = try store_mod.MatrixStore.open(allocator, db_path);
    defer store.close();
    try store.recordProfileScope("https://example.com", "@alice:hs", "DEVICE");
    try store.upsertRoom("!join:hs", "Join Room", "m.megolm.v1.aes-sha2");
    try store.upsertRoomLifecycle("!invite:hs", "invite", null, null);
    try store.upsertAccountData("", "m.direct", "{\"@alice:hs\":[\"!join:hs\"]}");
    try store.upsertAccountData("!join:hs", "m.tag", "{\"tags\":{\"work\":{\"order\":0.5}}}");
    try store.insertRoomEvent(
        "$ev1",
        "!join:hs",
        "@alice:hs",
        "m.room.message",
        "{\"body\":\"hello\",\"msgtype\":\"m.text\",\"m.relates_to\":{\"m.in_reply_to\":{\"event_id\":\"$root\"}}}",
        null,
        100,
    );
    try store.insertRoomReceipt("!join:hs", "$ev1", "@bob:hs", "m.read", 1234, 1235);

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(allocator);

    try run(allocator, &.{"rooms"}, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    try std.testing.expectEqualStrings(
        "!join:hs\tjoin\tJoin Room\tm.megolm.v1.aes-sha2\n" ++
            "!invite:hs\tinvite\t<none>\t<none>\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{ "account-data", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const account_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer account_parsed.deinit();
    const account_rows = switch (account_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), account_rows.items.len);
    var saw_account = false;
    var saw_room = false;
    for (account_rows.items) |item| {
        const row = switch (item) {
            .object => |value| value,
            else => return error.ExpectedJsonObject,
        };
        const scope = row.get("scope").?.string;
        if (std.mem.eql(u8, scope, "account")) {
            saw_account = true;
            try std.testing.expect(row.get("room_id").? == .null);
            try std.testing.expectEqualStrings("m.direct", row.get("event_type").?.string);
        } else if (std.mem.eql(u8, scope, "room")) {
            saw_room = true;
            try std.testing.expectEqualStrings("!join:hs", row.get("room_id").?.string);
            try std.testing.expectEqualStrings("m.tag", row.get("event_type").?.string);
        } else {
            return error.UnexpectedScope;
        }
    }
    try std.testing.expect(saw_account);
    try std.testing.expect(saw_room);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{"account-data"}, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "account\t<account>\tm.direct\t{\"@alice:hs\":[\"!join:hs\"]}\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "room\t!join:hs\tm.tag\t{\"tags\":{\"work\":{\"order\":0.5}}}\n") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{ "history", "!join:hs" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    try std.testing.expectEqualStrings(
        "100\t$ev1\t@alice:hs\thello\treply\t$root\t1\t@bob:hs\tm.read\t1234\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{ "history", "!join:hs", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    const history_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
    defer history_parsed.deinit();
    const history_rows = switch (history_parsed.value) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 1), history_rows.items.len);
    const history_row = switch (history_rows.items[0]) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("hello", history_row.get("body").?.string);
    try std.testing.expectEqualStrings("m.text", history_row.get("message_type").?.string);
    const relation_summary = switch (history_row.get("relation_summary").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    const receipt_summary = switch (history_row.get("receipt_summary").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("reply", relation_summary.get("kind").?.string);
    try std.testing.expectEqualStrings("$root", relation_summary.get("related_event_id").?.string);
    try std.testing.expectEqual(@as(i64, 1), receipt_summary.get("receipt_count").?.integer);
    try std.testing.expectEqualStrings("@bob:hs", receipt_summary.get("latest_user_id").?.string);
    try std.testing.expectEqualStrings("m.read", receipt_summary.get("latest_receipt_type").?.string);
    try std.testing.expectEqual(@as(i64, 1234), receipt_summary.get("latest_receipt_ts").?.integer);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try run(allocator, &.{ "history", "!join:hs" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\treply\t$root\t1\t@bob:hs\tm.read\t1234") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops with no command prints usage without error" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.startsWith(u8, stdout_buf.items, "Usage:\n"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops history command renders multi-event json array" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const home_dir = try std.fs.path.join(allocator, &.{ root, "home" });
    defer allocator.free(home_dir);
    try std_compat.fs.cwd().makePath(home_dir);

    const config_dir = try std.fs.path.join(allocator, &.{ home_dir, ".config", "nullclaw" });
    defer allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ config_dir, "credentials.json" });
    defer allocator.free(creds_path);
    {
        const file = try std_compat.fs.cwd().createFile(creds_path, .{});
        defer file.close();
        try file.writeAll("{\"homeserver\":\"https://example.com\",\"access_token\":\"token\",\"device_id\":\"DEVICE\",\"user_id\":\"@alice:hs\"}");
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

    const db_path = try matrixDbPath(allocator, "https://example.com", "@alice:hs", "DEVICE", creds_path);
    defer allocator.free(db_path);
    if (std.fs.path.dirname(db_path)) |dir| try std_compat.fs.cwd().makePath(dir);

    var store = try store_mod.MatrixStore.open(allocator, db_path);
    defer store.close();
    try store.insertRoomEvent(
        "$ev1",
        "!room:hs",
        "@alice:hs",
        "m.room.message",
        "{\"body\":\"raw-1\"}",
        "{\"body\":\"hello 1\",\"msgtype\":\"m.text\"}",
        100,
    );
    try store.insertRoomEvent(
        "$ev2",
        "!room:hs",
        "@bob:hs",
        "m.room.message",
        "{\"body\":\"raw-2\"}",
        null,
        200,
    );

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(allocator);

    try run(allocator, &.{ "history", "!room:hs", "2", "--json" }, stdout_buf.writer(allocator), stderr_buf.writer(allocator));

    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, stdout_buf.items, .{});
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
            try std.testing.expectEqualStrings("hello 1", object.get("body").?.string);
            try std.testing.expectEqualStrings("m.text", object.get("message_type").?.string);
        } else if (std.mem.eql(u8, event_id, "$ev2")) {
            saw_ev2 = true;
            try std.testing.expectEqualStrings("raw-2", object.get("body").?.string);
            try std.testing.expect(object.get("message_type").? == .null);
        }
    }
    try std.testing.expect(saw_ev1);
    try std.testing.expect(saw_ev2);
}
