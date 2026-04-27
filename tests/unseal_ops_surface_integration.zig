const std = @import("std");
const compat = @import("compat");

const unseal_test_exports = @import("unseal_test_exports");
const ops_surface_mod = unseal_test_exports.ops_surface;
const store_mod = unseal_test_exports.matrix_store;

const c = @cImport({
    @cInclude("stdlib.h");
});

const HomeState = struct {
    previous_home: ?[]u8,
    previous_home_z: ?[:0]u8,
    home_z: [:0]u8,
};

fn setHome(home_dir: []const u8) !HomeState {
    const previous_home = compat.process.getEnvVarOwned(std.testing.allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
    const previous_home_z = if (previous_home) |value| try std.testing.allocator.dupeZ(u8, value) else null;
    const home_z = try std.testing.allocator.dupeZ(u8, home_dir);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    return .{
        .previous_home = previous_home,
        .previous_home_z = previous_home_z,
        .home_z = home_z,
    };
}

fn restoreHome(state: HomeState) void {
    std.testing.allocator.free(state.home_z);
    if (state.previous_home_z) |value_z| {
        _ = c.setenv("HOME", value_z.ptr, 1);
        std.testing.allocator.free(value_z);
    } else {
        _ = c.unsetenv("HOME");
    }
    if (state.previous_home) |value| std.testing.allocator.free(value);
}

fn absolutePathExists(path: []const u8) bool {
    compat.fs.accessAbsolute(path, .{}) catch return false;
    return true;
}

fn makePathAbsoluteAware(path: []const u8) !void {
    if (path.len == 0) return;
    if (std.fs.path.isAbsolute(path)) {
        if (absolutePathExists(path)) return;
        const parent = std.fs.path.dirname(path) orelse return;
        if (!std.mem.eql(u8, parent, path)) try makePathAbsoluteAware(parent);
        compat.fs.makeDirAbsolute(path) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        return;
    }

    try compat.fs.cwd().makePath(path);
}

test "ops runtime-status command renders consolidated runtime state as json" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try makePathAbsoluteAware(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try makePathAbsoluteAware(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    try compat.fs.cwd().writeFile(.{ .sub_path = creds_path, .data = "{\"homeserver\":\"https://example.com\",\"access_token\":\"tok_abc\",\"device_id\":\"DEVTEST\",\"user_id\":\"@alice:example.com\"}" });

    const db_path = try ops_surface_mod.matrixDbPath(
        std.testing.allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVTEST",
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try makePathAbsoluteAware(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    const recent_sync_ms = compat.time.milliTimestamp();
    try store.recordProfileScope("https://example.com", "@alice:example.com", "DEVTEST");
    try store.recordSuccessfulSyncAt("s-sync-status", recent_sync_ms);

    const home_state = try setHome(home_dir);
    defer restoreHome(home_state);

    var stdout_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stdout_buf.deinit();
    var stderr_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stderr_buf.deinit();

    try ops_surface_mod.run(std.testing.allocator, &.{ "runtime-status", "--json" }, &stdout_buf.writer, &stderr_buf.writer);

    const expected_prefix = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"sync_status\":{{\"sync_token\":\"s-sync-status\",\"last_successful_sync_at_ms\":{}",
        .{recent_sync_ms},
    );
    defer std.testing.allocator.free(expected_prefix);

    try std.testing.expect(std.mem.startsWith(u8, stdout_buf.written(), expected_prefix));
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.written(), "\"readiness\":{\"state\":\"ready\",\"freshness_state\":\"fresh\"") != null);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.written().len);
}

test "ops rooms command renders normalized room summaries as json" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try makePathAbsoluteAware(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try makePathAbsoluteAware(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    try compat.fs.cwd().writeFile(.{ .sub_path = creds_path, .data = "{\"homeserver\":\"https://example.com\",\"access_token\":\"tok_abc\",\"device_id\":\"DEVTEST\",\"user_id\":\"@alice:example.com\"}" });

    const db_path = try ops_surface_mod.matrixDbPath(
        std.testing.allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVTEST",
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try makePathAbsoluteAware(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
    try store.upsertRoom("!beta:hs", null, null);

    const home_state = try setHome(home_dir);
    defer restoreHome(home_state);

    var stdout_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stdout_buf.deinit();
    var stderr_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stderr_buf.deinit();

    try ops_surface_mod.run(std.testing.allocator, &.{ "rooms", "--json" }, &stdout_buf.writer, &stderr_buf.writer);

    try std.testing.expectEqualStrings(
        "[{\"room_id\":\"!alpha:hs\",\"lifecycle_state\":\"join\",\"name\":\"Alpha\",\"encryption_algorithm\":\"m.megolm.v1.aes-sha2\"},{\"room_id\":\"!beta:hs\",\"lifecycle_state\":\"join\",\"name\":null,\"encryption_algorithm\":null}]\n",
        stdout_buf.written(),
    );
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.written().len);
}

test "ops history command renders multi-event history as json array" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try makePathAbsoluteAware(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try makePathAbsoluteAware(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    try compat.fs.cwd().writeFile(.{ .sub_path = creds_path, .data = "{\"homeserver\":\"https://example.com\",\"access_token\":\"tok_abc\",\"device_id\":\"DEVTEST\",\"user_id\":\"@alice:example.com\"}" });

    const db_path = try ops_surface_mod.matrixDbPath(
        std.testing.allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVTEST",
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try makePathAbsoluteAware(db_dir);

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

    const home_state = try setHome(home_dir);
    defer restoreHome(home_state);

    var stdout_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stdout_buf.deinit();
    var stderr_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stderr_buf.deinit();

    try ops_surface_mod.run(std.testing.allocator, &.{ "history", "!alpha:hs", "--json" }, &stdout_buf.writer, &stderr_buf.writer);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, stdout_buf.written(), .{});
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
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.written().len);
}

test "ops runtime-status command accepts writer interface pointers from entry wiring" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);

    const home_dir = try std.fs.path.join(std.testing.allocator, &.{ path, "home" });
    defer std.testing.allocator.free(home_dir);
    try makePathAbsoluteAware(home_dir);

    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ home_dir, ".config", "nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try makePathAbsoluteAware(config_dir);

    const creds_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "credentials.json" });
    defer std.testing.allocator.free(creds_path);
    try compat.fs.cwd().writeFile(.{ .sub_path = creds_path, .data = "{\"homeserver\":\"https://example.com\",\"access_token\":\"tok_abc\",\"device_id\":\"DEVTEST\",\"user_id\":\"@alice:example.com\"}" });

    const db_path = try ops_surface_mod.matrixDbPath(
        std.testing.allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVTEST",
        creds_path,
    );
    defer std.testing.allocator.free(db_path);
    const db_dir = std.fs.path.dirname(db_path) orelse return error.ExpectedDbDir;
    try makePathAbsoluteAware(db_dir);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
    try store.recordProfileScope("https://example.com", "@alice:example.com", "DEVTEST");
    try store.recordSuccessfulSyncAt("s-sync-status", 1_000);

    const home_state = try setHome(home_dir);
    defer restoreHome(home_state);

    var stdout_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stdout_buf.deinit();
    var stderr_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stderr_buf.deinit();
    try ops_surface_mod.run(
        std.testing.allocator,
        &.{"runtime-status"},
        &stdout_buf.writer,
        &stderr_buf.writer,
    );
    try std.testing.expect(stdout_buf.written().len != 0);
}
