const std = @import("std");
const std_compat = @import("compat");
const config_mod = @import("../config.zig");

fn overlayUnsealChannel(
    cfg: *config_mod.Config,
    homeserver: []const u8,
    creds_path: []const u8,
) !void {
    const arena = cfg.allocator;

    if (cfg.channels.unseal.len == 0) {
        const unseal_entry = config_mod.UnsealConfig{
            .homeserver = try arena.dupe(u8, homeserver),
            .credentials_path = try arena.dupe(u8, creds_path),
        };
        cfg.channels.unseal = try arena.dupe(config_mod.UnsealConfig, &.{unseal_entry});
        return;
    }

    var updated = try arena.dupe(config_mod.UnsealConfig, cfg.channels.unseal);
    updated[0].homeserver = try arena.dupe(u8, homeserver);
    updated[0].credentials_path = try arena.dupe(u8, creds_path);
    cfg.channels.unseal = updated;
}

fn buildUnsealConfigFromHome(
    backing_allocator: std.mem.Allocator,
    home: []const u8,
    homeserver: []const u8,
    creds_path: []const u8,
) !config_mod.Config {
    const arena_ptr = try backing_allocator.create(std.heap.ArenaAllocator);
    arena_ptr.* = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer {
        arena_ptr.deinit();
        backing_allocator.destroy(arena_ptr);
    }
    const arena = arena_ptr.allocator();

    const config_dir = try std.fs.path.join(arena, &.{ home, ".nullclaw" });
    const config_path = try std.fs.path.join(arena, &.{ config_dir, "config.json" });
    const workspace_dir = try std.fs.path.join(arena, &.{ config_dir, "workspace" });

    var cfg = config_mod.Config{
        .workspace_dir = workspace_dir,
        .config_path = config_path,
        .allocator = arena,
        .arena = arena_ptr,
        .tunnel = .{ .provider = "none" },
    };

    if (std.fs.openFileAbsolute(config_path, .{})) |file| {
        defer file.close();
        const content = try file.readToEndAlloc(arena, 1024 * 64);
        cfg.parseJson(content) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    } else |_| {}

    try overlayUnsealChannel(&cfg, homeserver, creds_path);

    cfg.gateway_host = cfg.gateway.host;
    cfg.gateway_port = cfg.gateway.port;
    cfg.workspace_only = cfg.autonomy.workspace_only;
    cfg.max_actions_per_hour = cfg.autonomy.max_actions_per_hour;
    cfg.syncFlatFields();

    return cfg;
}

pub fn buildUnsealConfig(
    backing_allocator: std.mem.Allocator,
    homeserver: []const u8,
    creds_path: []const u8,
) !config_mod.Config {
    const home = std.process.getEnvVarOwned(backing_allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => {
            std.debug.print("error: HOME environment variable not set\n", .{});
            std.process.exit(1);
        },
        else => return err,
    };
    defer backing_allocator.free(home);
    return buildUnsealConfigFromHome(backing_allocator, home, homeserver, creds_path);
}

test "buildUnsealConfigFromHome wires unseal channel and derived paths" {
    var cfg = try buildUnsealConfigFromHome(std.testing.allocator, "/home/alice", "https://example.com", "/home/alice/.config/nullclaw/credentials.json");
    defer cfg.deinit();

    try std.testing.expectEqualStrings("/home/alice/.nullclaw/workspace", cfg.workspace_dir);
    try std.testing.expectEqualStrings("/home/alice/.nullclaw/config.json", cfg.config_path);
    try std.testing.expectEqual(@as(usize, 1), cfg.channels.unseal.len);
    try std.testing.expectEqualStrings("https://example.com", cfg.channels.unseal[0].homeserver);
    try std.testing.expectEqualStrings("/home/alice/.config/nullclaw/credentials.json", cfg.channels.unseal[0].credentials_path.?);
}

test "buildUnsealConfigFromHome preserves file-backed unseal approval settings" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(tmp_path);
    const config_dir = try std.fs.path.join(std.testing.allocator, &.{ tmp_path, ".nullclaw" });
    defer std.testing.allocator.free(config_dir);
    try tmp.dir.makePath(".nullclaw");
    const config_path = try std.fs.path.join(std.testing.allocator, &.{ config_dir, "config.json" });
    defer std.testing.allocator.free(config_path);
    const config_json =
        \\{
        \\  "channels": {
        \\    "unseal": {
        \\      "accounts": {
        \\        "default": {
        \\        "homeserver": "https://old.example.com",
        \\        "credentials_path": "/tmp/old-creds.json",
        \\        "approval_mode": "off",
        \\        "approval_timeout_s": 111
        \\        }
        \\      }
        \\    }
        \\  }
        \\}
    ;
    try tmp.dir.writeFile(.{ .sub_path = ".nullclaw/config.json", .data = config_json });

    var cfg = try buildUnsealConfigFromHome(std.testing.allocator, tmp_path, "https://example.com", "/home/alice/.config/nullclaw/credentials.json");
    defer cfg.deinit();

    try std.testing.expectEqual(@as(usize, 1), cfg.channels.unseal.len);
    try std.testing.expectEqualStrings("https://example.com", cfg.channels.unseal[0].homeserver);
    try std.testing.expectEqualStrings("/home/alice/.config/nullclaw/credentials.json", cfg.channels.unseal[0].credentials_path.?);
    try std.testing.expectEqualStrings("off", cfg.channels.unseal[0].approval_mode);
    try std.testing.expectEqual(@as(u32, 111), cfg.channels.unseal[0].approval_timeout_s);
}
