const std = @import("std");
const config_mod = @import("../config.zig");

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

    const unseal_entry = config_mod.UnsealConfig{
        .homeserver = try arena.dupe(u8, homeserver),
        .credentials_path = try arena.dupe(u8, creds_path),
        .approval_mode = "off",
    };
    const unseal_slice = try arena.dupe(config_mod.UnsealConfig, &.{unseal_entry});

    var cfg = config_mod.Config{
        .workspace_dir = workspace_dir,
        .config_path = config_path,
        .allocator = arena,
        .arena = arena_ptr,
        .channels = .{ .unseal = unseal_slice },
        .tunnel = .{ .provider = "none" },
    };

    cfg.gateway_host = cfg.gateway.host;
    cfg.gateway_port = cfg.gateway.port;
    cfg.workspace_only = cfg.autonomy.workspace_only;
    cfg.max_actions_per_hour = cfg.autonomy.max_actions_per_hour;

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
