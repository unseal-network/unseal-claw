fn testStdoutFile() @import("std").fs.File {
    // Regression: zig test --listen=- uses stdout for the test protocol.
    return if (@import("builtin").is_test) @import("std").fs.File.stderr() else @import("std").fs.File.stdout();
}
const builtin = @import("builtin");
const std = @import("std");
const std_compat = @import("compat");
const yc = @import("nullclaw");
const c = @cImport({
    @cInclude("stdlib.h");
});

const ops = yc.unseal_ops;
const chat = yc.unseal_chat;
const unseal_runtime = yc.unseal_runtime_ingress;
const unseal_setup = yc.unseal_setup;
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
    \\  unseal chat ...      Talk to a cloud agent locally or online
    \\  unseal ops ...       Run headless Matrix operations
    \\  unseal version       Print version
    \\  unseal help           Print this help
    \\
    \\ENVIRONMENT:
    \\  UNSEAL_HOMESERVER    Override homeserver URL (default: https://unseal.network)
    \\  UNSEAL_A2D_DEBUG     Enable sensitive A2D debug logs for decrypted payloads and task lifecycle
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

const LoginResult = struct {
    creds: unseal_setup.Credentials,
    fresh_login: bool,

    fn deinit(self: *LoginResult, allocator: std.mem.Allocator) void {
        self.creds.deinit(allocator);
    }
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
    testStdoutFile().writeAll(USAGE) catch {};
}

fn printVersion() void {
    var buf: [64]u8 = undefined;
    var bw = testStdoutFile().writer(&buf);
    bw.interface.print("unseal {s}\n", .{VERSION}) catch {};
    bw.interface.flush() catch {};
}

fn repairArgsWantJson(args: []const []const u8) bool {
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--json")) return true;
    }
    return false;
}

fn shouldSuppressRepairOpsError(args: []const []const u8, err: anyerror) bool {
    if (!(err == error.InvalidArguments or err == error.UnknownCommand or err == error.NotSupported or err == error.InvalidRecoveryBundle or err == error.UnsupportedRecoveryBundleVersion or err == error.MissingRecoveryAccount or err == error.RefreshDeviceKeysFailed or err == error.InvalidRecoveryKeyInput)) return false;
    if (args.len == 0 or !std.mem.eql(u8, args[0], "repair")) return false;
    return repairArgsWantJson(args);
}

fn flushIfSupported(writer: anytype) void {
    const writer_type = @TypeOf(writer);
    switch (@typeInfo(writer_type)) {
        .pointer => {
            if (@hasDecl(@TypeOf(writer.*), "flush")) {
                writer.flush() catch {};
            }
        },
        else => {
            if (@hasDecl(writer_type, "flush")) {
                writer.flush() catch {};
            }
        },
    }
}

fn flushAllowingPipeClose(writer: anytype) !void {
    const writer_type = @TypeOf(writer);
    switch (@typeInfo(writer_type)) {
        .pointer => {
            if (@hasDecl(@TypeOf(writer.*), "flush")) {
                writer.flush() catch |err| switch (@as(anyerror, err)) {
                    error.BrokenPipe, error.WriteFailed => {},
                    else => return err,
                };
            }
        },
        else => {
            if (@hasDecl(writer_type, "flush")) {
                writer.flush() catch |err| switch (@as(anyerror, err)) {
                    error.BrokenPipe, error.WriteFailed => {},
                    else => return err,
                };
            }
        },
    }
}

fn ensureLoggedIn(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    creds_path: []const u8,
    debug_verify: bool,
    quiet: bool,
) !LoginResult {
    if (try unseal_setup.loadCredentials(allocator, creds_path)) |existing| {
        var creds = existing;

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

        if (!quiet) {
            var buf: [512]u8 = undefined;
            var bw = testStdoutFile().writer(&buf);
            bw.interface.print("Logged in as {s} on {s}\n", .{ creds.user_id, creds.homeserver }) catch {};
            bw.interface.flush() catch {};
        }
        return .{ .creds = creds, .fresh_login = false };
    }

    var bw_buf: [256]u8 = undefined;
    var bw = testStdoutFile().writer(&bw_buf);
    if (!quiet) {
        try bw.interface.print("No credentials found. Starting login to {s}...\n", .{homeserver});
        try bw.interface.flush();
    }

    const new_creds = unseal_setup.runMasSetup(allocator, .{
        .homeserver = homeserver,
        .credentials_path = creds_path,
        .transport = unseal_setup.stdTransport,
        .debug_http = true,
        .debug_verify = debug_verify,
    }) catch |err| {
        std.debug.print("error: login failed: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };

    if (!quiet) {
        try bw.interface.print("Login successful! Logged in as {s}\n", .{new_creds.user_id});
        try bw.interface.print("Credentials saved to {s}\n", .{creds_path});
        try bw.interface.flush();
    }
    return .{ .creds = new_creds, .fresh_login = true };
}

fn subcommandRequiresLogin(subcmd: []const u8, subargs: []const []const u8) bool {
    if (std.mem.eql(u8, subcmd, "ops")) {
        if (subargs.len == 0) return false;
        const first = subargs[0];
        return !std.mem.eql(u8, first, "help") and
            !std.mem.eql(u8, first, "--help") and
            !std.mem.eql(u8, first, "-h");
    }
    if (std.mem.eql(u8, subcmd, "chat")) {
        if (subargs.len == 0) return false;
        for (subargs) |arg| {
            if (std.mem.eql(u8, arg, "help") or std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
                return false;
            }
        }
        return true;
    }
    return false;
}

fn ensureSubcommandLogin(allocator: std.mem.Allocator, homeserver: []const u8, debug_verify: bool) !void {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    const dir = std.fs.path.dirname(creds_path) orelse ".";
    std_compat.fs.cwd().makePath(dir) catch |err| {
        if (err != error.PathAlreadyExists) return err;
    };

    var login = try ensureLoggedIn(allocator, homeserver, creds_path, debug_verify, true);
    defer login.deinit(allocator);
}

fn runRuntime(allocator: std.mem.Allocator, debug_verify: bool) !void {
    const homeserver = try resolveHomeserver(allocator);
    defer allocator.free(homeserver);

    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    const dir = std.fs.path.dirname(creds_path) orelse ".";
    std_compat.fs.cwd().makePath(dir) catch |err| {
        if (err != error.PathAlreadyExists) {
            std.debug.print("error: cannot create credentials directory {s}: {s}\n", .{ dir, @errorName(err) });
            std.process.exit(1);
        }
    };

    var login = try ensureLoggedIn(allocator, homeserver, creds_path, debug_verify, false);
    defer login.deinit(allocator);

    var runtime = try unseal_runtime.IngressRuntime.initFromLogin(
        allocator,
        login.creds.homeserver,
        creds_path,
        unseal_setup.stdTransport,
        login.creds.access_token,
        login.creds.device_id,
        login.creds.user_id,
    );
    defer runtime.deinit();

    // NOTE: No unit test for this full entry wiring. Exercising it would require
    // process-level HOME env setup, interactive verification UI, and the long-lived
    // application daemon. The shared runtime-session lifecycle is covered in
    // setup.zig regression tests and build-level validation.
    if (login.fresh_login) {
        try unseal_setup.runVerificationIfNeeded(
            allocator,
            unseal_setup.stdTransport,
            runtime.sessionPtr(),
            login.creds,
            debug_verify,
        );
    } else {
        unseal_setup.runVerificationIfNeeded(
            allocator,
            unseal_setup.stdTransport,
            runtime.sessionPtr(),
            login.creds,
            debug_verify,
        ) catch |err| {
            log.warn("device verification failed: {s}", .{@errorName(err)});
        };
    }

    try initializeIngressRuntime(runtime);

    var bw_buf: [256]u8 = undefined;
    var bw = testStdoutFile().writer(&bw_buf);
    try bw.interface.print("unseal runtime starting (homeserver={s})\n", .{login.creds.homeserver});
    try bw.interface.flush();

    const runtime_config = runtime.configPtr();
    try daemon.run(allocator, runtime_config, runtime_config.gateway.host, runtime_config.gateway.port);
}

fn startIngressRuntime(runtime: anytype) !void {
    runtime.start() catch |err| switch (err) {
        error.SyncLoopAlreadyRunning => {
            log.warn("sync loop already running in another process; continuing with the existing owner", .{});
            return;
        },
        else => return err,
    };
}

fn bootstrapIngressRuntime(runtime: anytype) void {
    runtime.bootstrapCloudAgents() catch |err| {
        log.warn("auto agent context sync failed: {s}", .{@errorName(err)});
    };
}

fn initializeIngressRuntime(runtime: anytype) !void {
    // Bootstrap cloud contexts before starting the sync loop. This avoids
    // racing startup context.request sends with the freshly spawned daemon.
    bootstrapIngressRuntime(runtime);
    try startIngressRuntime(runtime);
}

test "startIngressRuntime tolerates SyncLoopAlreadyRunning" {
    const StubRuntime = struct {
        started: bool = false,

        fn start(self: *@This()) !void {
            self.started = true;
            return error.SyncLoopAlreadyRunning;
        }
    };

    var runtime = StubRuntime{};
    try startIngressRuntime(&runtime);
    try std.testing.expect(runtime.started);
}

test "startIngressRuntime propagates unexpected startup errors" {
    const StubRuntime = struct {
        fn start(_: *@This()) !void {
            return error.AccessDenied;
        }
    };

    var runtime = StubRuntime{};
    try std.testing.expectError(error.AccessDenied, startIngressRuntime(&runtime));
}

test "initializeIngressRuntime bootstraps cloud agents before starting sync" {
    const StubRuntime = struct {
        events: [2][]const u8 = undefined,
        count: usize = 0,

        fn bootstrapCloudAgents(self: *@This()) !void {
            self.events[self.count] = "bootstrap";
            self.count += 1;
        }

        fn start(self: *@This()) !void {
            self.events[self.count] = "start";
            self.count += 1;
        }
    };

    var runtime = StubRuntime{};
    try initializeIngressRuntime(&runtime);

    try std.testing.expectEqual(@as(usize, 2), runtime.count);
    try std.testing.expectEqualStrings("bootstrap", runtime.events[0]);
    try std.testing.expectEqualStrings("start", runtime.events[1]);
}

test "initializeIngressRuntime keeps startup alive when bootstrap fails" {
    const StubRuntime = struct {
        started: bool = false,

        fn bootstrapCloudAgents(_: *@This()) !void {
            return error.NoTargetDevices;
        }

        fn start(self: *@This()) !void {
            self.started = true;
        }
    };

    var runtime = StubRuntime{};
    try initializeIngressRuntime(&runtime);
    try std.testing.expect(runtime.started);
}

fn runWithArgs(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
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
    } else if (std.mem.eql(u8, subcmd, "chat")) {
        var chat_index: usize = 1;
        while (chat_index < args.len) : (chat_index += 1) {
            const arg = args[chat_index];
            if (std.mem.eql(u8, arg, "--unseal-verify-debug")) continue;
            if (std.mem.eql(u8, arg, "chat")) break;
        }
        const chat_args = if (chat_index + 1 < args.len) args[chat_index + 1 ..] else &.{};
        if (subcommandRequiresLogin(subcmd, chat_args)) {
            const homeserver = try resolveHomeserver(allocator);
            defer allocator.free(homeserver);
            try ensureSubcommandLogin(allocator, homeserver, options.debug_verify);
        }
        chat.run(allocator, chat_args, stdout, stderr) catch |err| {
            try stderr.print("error: {s}\n", .{@errorName(err)});
            flushIfSupported(stdout);
            flushIfSupported(stderr);
            std.process.exit(1);
        };
    } else if (std.mem.eql(u8, subcmd, "ops")) {
        var ops_index: usize = 1;
        while (ops_index < args.len) : (ops_index += 1) {
            const arg = args[ops_index];
            if (std.mem.eql(u8, arg, "--unseal-verify-debug")) continue;
            if (std.mem.eql(u8, arg, "ops")) break;
        }
        const ops_args = if (ops_index + 1 < args.len) args[ops_index + 1 ..] else &.{};
        if (subcommandRequiresLogin(subcmd, ops_args)) {
            const homeserver = try resolveHomeserver(allocator);
            defer allocator.free(homeserver);
            try ensureSubcommandLogin(allocator, homeserver, options.debug_verify);
        }
        ops.run(allocator, if (ops_index + 1 < args.len) args[ops_index + 1 ..] else &.{}, stdout, stderr) catch |err| {
            flushIfSupported(stdout);
            flushIfSupported(stderr);
            if (shouldSuppressRepairOpsError(ops_args, err)) {
                std.process.exit(1);
            }
            try stderr.print("error: {s}\n", .{@errorName(err)});
            flushIfSupported(stdout);
            flushIfSupported(stderr);
            std.process.exit(1);
        };
    } else if (std.mem.eql(u8, subcmd, "help") or
        std.mem.eql(u8, subcmd, "--help") or
        std.mem.eql(u8, subcmd, "-h"))
    {
        try stdout.writeAll(USAGE);
    } else {
        std.debug.print("Unknown command: {s}\n\n", .{subcmd});
        try stdout.writeAll(USAGE);
        std.process.exit(1);
    }
}

pub fn run(allocator: std.mem.Allocator) !void {
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    var out_buf: [1024]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    var stdout = testStdoutFile().writer(&out_buf);
    var stderr = std.fs.File.stderr().writer(&err_buf);
    try runWithArgs(allocator, args, &stdout.interface, &stderr.interface);
    try flushAllowingPipeClose(&stdout.interface);
    try flushAllowingPipeClose(&stderr.interface);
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

test "subcommandRequiresLogin gates ops and chat but not help paths" {
    try std.testing.expect(!subcommandRequiresLogin("ops", &.{}));
    try std.testing.expect(!subcommandRequiresLogin("ops", &.{"--help"}));
    try std.testing.expect(subcommandRequiresLogin("ops", &.{ "runtime-status", "--json" }));
    try std.testing.expect(!subcommandRequiresLogin("chat", &.{}));
    try std.testing.expect(!subcommandRequiresLogin("chat", &.{"--help"}));
    try std.testing.expect(subcommandRequiresLogin("chat", &.{ "--agent", "Cloud Agent", "--message", "hello" }));
}

const BrokenPipeFlushWriter = struct {
    fn flush(_: *BrokenPipeFlushWriter) error{BrokenPipe}!void {
        return error.BrokenPipe;
    }
};

const WriteFailedFlushWriter = struct {
    fn flush(_: *WriteFailedFlushWriter) error{WriteFailed}!void {
        return error.WriteFailed;
    }
};

const UnexpectedFlushWriter = struct {
    fn flush(_: *UnexpectedFlushWriter) error{AccessDenied}!void {
        return error.AccessDenied;
    }
};

test "flushAllowingPipeClose tolerates broken pipe and write failed" {
    // Regression: piping `unseal ... --json` into a consumer like `head` must not fail
    // after the command already wrote its output and only the final flush sees a closed pipe.
    var broken = BrokenPipeFlushWriter{};
    try flushAllowingPipeClose(&broken);

    var write_failed = WriteFailedFlushWriter{};
    try flushAllowingPipeClose(&write_failed);
}

test "flushAllowingPipeClose still propagates unexpected flush errors" {
    var writer = UnexpectedFlushWriter{};
    try std.testing.expectError(error.AccessDenied, flushAllowingPipeClose(&writer));
}

test "runWithArgs routes ops to grouped help without error" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "ops" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal ops runtime-status"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "runWithArgs routes ops rooms json through entry wiring" {
    const store_mod = yc.unseal_test_exports.matrix_store;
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

    try runWithArgs(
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

    try runWithArgs(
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

test "runWithArgs routes ops history explicit limit through entry wiring" {
    const store_mod = yc.unseal_test_exports.matrix_store;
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

    try runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "ops", "history", "!alpha:hs", "1" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expectEqualStrings("200\t$newer\t@bob:hs\tnewer\n", stdout_buf.items);
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "repair json failures suppress the entry error wrapper" {
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "request-room-key", "--json" }, error.NotSupported));
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "no-such-command", "--json" }, error.UnknownCommand));
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "reset-olm-session", "--json" }, error.InvalidArguments));
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "import-keys", "--json" }, error.InvalidRecoveryBundle));
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "import-keys", "--json" }, error.UnsupportedRecoveryBundleVersion));
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "export-keys", "--json" }, error.MissingRecoveryAccount));
    // Regression: restore-secret-storage JSON invalid recovery-key-file input is already rendered by ops.zig.
    try std.testing.expect(shouldSuppressRepairOpsError(&.{ "repair", "restore-secret-storage", "--recovery-key-file", "missing-recovery-key.txt", "--json" }, error.InvalidRecoveryKeyInput));
    try std.testing.expect(!shouldSuppressRepairOpsError(&.{ "repair", "request-room-key" }, error.NotSupported));
    try std.testing.expect(!shouldSuppressRepairOpsError(&.{ "rooms", "--json" }, error.NotSupported));
}

test "runWithArgs routes ops runtime-status json through entry wiring" {
    const store_mod = yc.unseal_test_exports.matrix_store;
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

    try runWithArgs(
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

test "runWithArgs routes ops after global verify flag" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    // Regression: global flags must not shift the ops subcommand slice.
    try runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "--unseal-verify-debug", "ops" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "Read commands:"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "runWithArgs routes top-level chat through entry wiring" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "chat", "--help" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal chat --agent"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}
