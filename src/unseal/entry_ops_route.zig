const std = @import("std");
const std_compat = @import("compat");
const c = @cImport({
    @cInclude("stdlib.h");
});

const ops = @import("ops.zig");
const store_mod = @import("matrix/store.zig");
const unseal_setup = @import("setup.zig");

pub fn runOpsFromArgs(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--unseal-verify-debug")) continue;
        if (std.mem.eql(u8, arg, "ops")) {
            return ops.run(allocator, if (i + 1 < args.len) args[i + 1 ..] else &.{}, stdout, stderr);
        }
        return error.NotOpsSubcommand;
    }
    return error.NotOpsSubcommand;
}

test "ops entry routes grouped help without error" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "ops" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops runtime-status"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops entry routes rooms json through cli wiring" {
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
    try store.upsertAccountData("", "m.direct", "{\"@alice:example.com\":[\"!alpha:hs\"]}");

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

    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "ops", "rooms", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings(
        "[{\"room_id\":\"!alpha:hs\",\"lifecycle_state\":\"join\",\"name\":\"Alpha\",\"encryption_algorithm\":\"m.megolm.v1.aes-sha2\"}]\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);

    stdout_buf.clearRetainingCapacity();
    stderr_buf.clearRetainingCapacity();

    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "ops", "account-data", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings(
        "[{\"scope\":\"account\",\"room_id\":null,\"event_type\":\"m.direct\",\"content_json\":\"{\\\"@alice:example.com\\\":[\\\"!alpha:hs\\\"]}\"}]\n",
        stdout_buf.items,
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops entry routes history explicit limit through cli wiring" {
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
        "$older",
        "!alpha:hs",
        "@alice:hs",
        "m.room.message",
        "{\"body\":\"older\"}",
        null,
        100,
    );
    try store.insertRoomEvent(
        "$newer",
        "!alpha:hs",
        "@bob:hs",
        "m.room.message",
        "{\"body\":\"newer\"}",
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

    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "ops", "history", "!alpha:hs", "1" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings("200\t$newer\t@bob:hs\tnewer\n", stdout_buf.items);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops entry routes runtime-status json through cli wiring" {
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
    try store.setSyncTokenAt("s-entry", 1_000);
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

    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "ops", "runtime-status", "--json" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.startsWith(
        u8,
        stdout_buf.items,
        "{\"sync_status\":{\"sync_token\":\"s-entry\",\"last_successful_sync_at_ms\":",
    ));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"readiness\":{\"state\":\"ready\",\"freshness_state\":\"fresh\"") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "ops entry routes ops after global verify flag" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    // Regression: global flags must not shift the ops subcommand slice.
    try runOpsFromArgs(
        std.testing.allocator,
        &.{ "unseal", "--unseal-verify-debug", "ops" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Read commands:"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}
