const std = @import("std");
const yc = @import("nullclaw");

const config_bridge = @import("config_bridge.zig");
const ops = @import("ops.zig");
const unseal_setup = @import("setup.zig");
const daemon = yc.daemon;

const log = std.log.scoped(.main);

const DEFAULT_HOMESERVER = "https://unseal.network";
const DEFAULT_CREDENTIALS_PATH_SUFFIX = ".config/nullclaw/credentials.json";
const VERSION = "0.1.0-unseal";

const USAGE =
    \\unseal — local AI agent runtime for unseal.network
    \\
    \\USAGE:
    \\  unseal               Start the runtime (authenticates automatically on first run)
    \\  unseal ops ...       Run headless Matrix operations
    \\  unseal version       Print version
    \\  unseal help           Print this help
    \\
    \\ENVIRONMENT:
    \\  UNSEAL_HOMESERVER    Override homeserver URL (default: https://unseal.network)
    \\
;

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => {
            std.debug.print("error: HOME environment variable not set\n", .{});
            std.process.exit(1);
        },
        else => return err,
    };
    defer allocator.free(home);
    return std.fs.path.join(allocator, &.{ home, DEFAULT_CREDENTIALS_PATH_SUFFIX });
}

fn resolveHomeserver(allocator: std.mem.Allocator) ![]u8 {
    return std.process.getEnvVarOwned(allocator, "UNSEAL_HOMESERVER") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => allocator.dupe(u8, DEFAULT_HOMESERVER),
        else => return err,
    };
}

pub const CliOptions = struct {
    debug_verify: bool = false,
    subcmd: ?[]const u8 = null,
};

pub fn parseCliOptions(args: []const []const u8) CliOptions {
    var options: CliOptions = .{};

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--unseal-verify-debug")) {
            options.debug_verify = true;
            continue;
        }

        if (options.subcmd == null) {
            options.subcmd = arg;
        }
    }

    return options;
}

fn printUsage() void {
    std.fs.File.stdout().writeAll(USAGE) catch {};
}

fn printVersion() void {
    var buf: [64]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    bw.interface.print("unseal {s}\n", .{VERSION}) catch {};
    bw.interface.flush() catch {};
}

fn ensureLoggedIn(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    creds_path: []const u8,
    debug_verify: bool,
) !void {
    if (try unseal_setup.loadCredentials(allocator, creds_path)) |existing| {
        var creds = existing;
        defer creds.deinit(allocator);

        if (creds.device_session_token) |dst| {
            const mas = unseal_setup.discoverMas(allocator, unseal_setup.stdTransport, creds.homeserver) catch null;
            if (mas) |m| {
                defer m.deinit(allocator);
                if (unseal_setup.exchangeDeviceSession(allocator, unseal_setup.stdTransport, m.issuer, dst)) |refreshed| {
                    allocator.free(creds.access_token);
                    creds.access_token = refreshed.access_token;
                    unseal_setup.saveCredentials(allocator, creds_path, creds) catch |err| {
                        log.warn("could not save refreshed credentials: {s}", .{@errorName(err)});
                    };
                    log.info("access_token refreshed via device_session_token", .{});
                } else |err| {
                    log.warn("device_session_token exchange failed: {s}, continuing with stored token", .{@errorName(err)});
                }
            }
        }

        var buf: [512]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&buf);
        bw.interface.print("Logged in as {s} on {s}\n", .{ creds.user_id, creds.homeserver }) catch {};
        bw.interface.flush() catch {};
        unseal_setup.runVerificationIfNeeded(allocator, unseal_setup.stdTransport, creds, creds_path, debug_verify) catch |err| {
            log.warn("device verification failed: {s}", .{@errorName(err)});
        };
        return;
    }

    var bw_buf: [256]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&bw_buf);
    try bw.interface.print("No credentials found. Starting login to {s}...\n", .{homeserver});
    try bw.interface.flush();

    var new_creds = unseal_setup.runMasSetup(allocator, .{
        .homeserver = homeserver,
        .credentials_path = creds_path,
        .transport = unseal_setup.stdTransport,
        .debug_http = true,
        .debug_verify = debug_verify,
    }) catch |err| {
        std.debug.print("error: login failed: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    defer new_creds.deinit(allocator);

    try bw.interface.print("Login successful! Logged in as {s}\n", .{new_creds.user_id});
    try bw.interface.print("Credentials saved to {s}\n", .{creds_path});
    try bw.interface.flush();
}

fn runRuntime(allocator: std.mem.Allocator, debug_verify: bool) !void {
    const homeserver = try resolveHomeserver(allocator);
    defer allocator.free(homeserver);

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    const dir = std.fs.path.dirname(creds_path) orelse ".";
    std.fs.cwd().makePath(dir) catch |err| {
        if (err != error.PathAlreadyExists) {
            std.debug.print("error: cannot create credentials directory {s}: {s}\n", .{ dir, @errorName(err) });
            std.process.exit(1);
        }
    };

    try ensureLoggedIn(allocator, homeserver, creds_path, debug_verify);

    var cfg = try config_bridge.buildUnsealConfig(allocator, homeserver, creds_path);
    defer cfg.deinit();

    var bw_buf: [256]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&bw_buf);
    try bw.interface.print("unseal runtime starting (homeserver={s})\n", .{homeserver});
    try bw.interface.flush();

    try daemon.run(allocator, &cfg, cfg.gateway.host, cfg.gateway.port);
}

pub fn run(allocator: std.mem.Allocator) !void {
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    const options = parseCliOptions(args);

    if (options.subcmd == null) {
        try runRuntime(allocator, options.debug_verify);
        return;
    }

    const subcmd = options.subcmd.?;

    if (std.mem.eql(u8, subcmd, "version") or
        std.mem.eql(u8, subcmd, "--version") or
        std.mem.eql(u8, subcmd, "-V"))
    {
        printVersion();
    } else if (std.mem.eql(u8, subcmd, "ops")) {
        var out_buf: [1024]u8 = undefined;
        var err_buf: [1024]u8 = undefined;
        var stdout = std.fs.File.stdout().writer(&out_buf);
        var stderr = std.fs.File.stderr().writer(&err_buf);
        ops.run(allocator, if (args.len > 2) args[2..] else &.{}, stdout.interface, stderr.interface) catch |err| {
            try stderr.interface.print("error: {s}\n", .{@errorName(err)});
            try stdout.interface.flush();
            try stderr.interface.flush();
            std.process.exit(1);
        };
        try stdout.interface.flush();
        try stderr.interface.flush();
    } else if (std.mem.eql(u8, subcmd, "help") or
        std.mem.eql(u8, subcmd, "--help") or
        std.mem.eql(u8, subcmd, "-h"))
    {
        printUsage();
    } else {
        std.debug.print("Unknown command: {s}\n\n", .{subcmd});
        printUsage();
        std.process.exit(1);
    }
}

test "parseCliOptions detects --unseal-verify-debug and no subcommand" {
    const args = [_][]const u8{
        "unseal",
        "--unseal-verify-debug",
    };

    const options = parseCliOptions(&args);
    try std.testing.expect(options.debug_verify);
    try std.testing.expect(options.subcmd == null);
}

test "parseCliOptions keeps first non-flag argument as subcommand" {
    const args = [_][]const u8{
        "unseal",
        "--unseal-verify-debug",
        "help",
    };

    const options = parseCliOptions(&args);
    try std.testing.expect(options.debug_verify);
    try std.testing.expect(options.subcmd != null);
    try std.testing.expectEqualStrings("help", options.subcmd.?);
}
