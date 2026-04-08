const std = @import("std");

const credentials_mod = @import("../credentials.zig");
const store_mod = @import("../matrix/store.zig");
const ops_models_mod = @import("ops_models.zig");
const ops_render_mod = @import("ops_render.zig");
const runtime_read_mod = @import("read.zig");

pub const OutputMode = ops_render_mod.OutputMode;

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

fn loadCredentials(allocator: std.mem.Allocator, credentials_path: []const u8) !?credentials_mod.Credentials {
    const raw = std.fs.cwd().readFileAlloc(allocator, credentials_path, 64 * 1024) catch |err| switch (err) {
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
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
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
    return store_mod.MatrixStore.open(allocator, db_path);
}

pub fn renderRoomsForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const rooms = try runtime_read_mod.listJoinedRooms(&store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try ops_render_mod.renderRoomSummaries(writer, rooms, mode);
}

pub fn renderSyncStatusForCredentialsPath(
    allocator: std.mem.Allocator,
    creds_path: []const u8,
    writer: anytype,
    mode: OutputMode,
) !void {
    var store = try openStoreForCredentials(allocator, creds_path);
    defer store.close();

    const status = try runtime_read_mod.readSyncStatus(&store, allocator, std.time.milliTimestamp());
    defer status.deinit(allocator);
    try ops_render_mod.renderSyncStatus(writer, status, mode);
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

    const status = try runtime_read_mod.readRuntimeStatus(&store, allocator, std.time.milliTimestamp());
    defer status.deinit(allocator);
    try ops_render_mod.renderRuntimeStatus(writer, status, mode);
}

pub fn printUsage(writer: anytype) !void {
    const out = writer;
    try out.writeAll(
        \\Usage:
        \\  unseal ops rooms [--json]
        \\  unseal ops sync-status [--json]
        \\  unseal ops runtime-status [--json]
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
        .sync_status => try renderSyncStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
        .runtime_status => try renderRuntimeStatusForCredentialsPath(allocator, creds_path, out, parsed.output_mode),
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

test "ops with no command prints usage without error" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try run(std.testing.allocator, &.{}, stdout_buf.writer(std.testing.allocator), stderr_buf.writer(std.testing.allocator));

    try std.testing.expect(std.mem.startsWith(u8, stdout_buf.items, "Usage:\n"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}
