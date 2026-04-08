const std = @import("std");
const builtin = @import("builtin");
const c = @cImport({
    @cInclude("stdlib.h");
});

const runtime_root = @import("runtime/root.zig");
const setup_mod = @import("setup.zig");
const requester_impl = if (builtin.is_test)
    struct {
        fn requestContextViaIngress(
            _: *LocalChatExecutor,
            _: []const u8,
            _: []const u8,
            _: setup_mod.Credentials,
        ) !void {
            return error.UnsupportedOperation;
        }
    }
else
    struct {
        const ingress_mod = @import("runtime/ingress.zig");

        fn requestContextViaIngress(
            runner: *LocalChatExecutor,
            agent_selector: []const u8,
            credentials_path: []const u8,
            creds: setup_mod.Credentials,
        ) !void {
            var runtime = try ingress_mod.IngressRuntime.initFromLogin(
                runner.allocator,
                creds.homeserver,
                credentials_path,
                setup_mod.stdTransport,
                creds.access_token,
                creds.device_id,
                creds.user_id,
            );
            defer runtime.deinit();

            try runtime.start();
            try runtime.requestContextFromSelectedAgent(agent_selector, "chat-local-refresh");
        }
    };

pub const ChatMode = runtime_root.ChatMode;
pub const OutputMode = runtime_root.ChatOutputMode;
pub const SingleTurnResult = runtime_root.ChatSingleTurnResult;
pub const ContextRequesterFn = runtime_root.ChatContextRequesterFn;
pub const LocalChatExecutor = runtime_root.LocalChatExecutor;

pub const ParsedCli = struct {
    mode: ChatMode = .local,
    agent_selector: []const u8,
    message: ?[]const u8 = null,
    repl: bool = false,
    output_mode: OutputMode = .text,
};

const USAGE =
    \\Usage:
    \\  unseal chat --agent <selector> [--message <text>] [--mode local|online] [--json]
    \\  unseal chat --agent <selector>
    \\
    \\Modes:
    \\  local   Default. Runs the selected cloud agent locally on this device.
    \\  online  Sends a single-turn request through Matrix DM.
    \\
    \\Examples:
    \\  unseal chat --agent "Cloud Agent" --message "hello"
    \\  unseal chat --agent "Cloud Agent"
    \\  unseal chat --mode online --agent "Cloud Agent" --message "hello" --json
    \\
;

pub fn parseCli(args: []const []const u8) !ParsedCli {
    var mode: ChatMode = .local;
    var agent_selector: ?[]const u8 = null;
    var message: ?[]const u8 = null;
    var repl = false;
    var output_mode: OutputMode = .text;

    var i: usize = 0;
    while (i < args.len) {
        const arg = args[i];
        i += 1;

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return error.ShowUsage;
        }
        if (std.mem.eql(u8, arg, "--json")) {
            output_mode = .json;
            continue;
        }
        if (std.mem.eql(u8, arg, "--repl")) {
            repl = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--mode")) {
            if (i >= args.len) return error.InvalidArguments;
            const value = args[i];
            i += 1;
            if (std.mem.eql(u8, value, "local")) {
                mode = .local;
            } else if (std.mem.eql(u8, value, "online")) {
                mode = .online;
            } else {
                return error.InvalidArguments;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--agent")) {
            if (agent_selector != null or i >= args.len) return error.InvalidArguments;
            agent_selector = args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--message")) {
            if (message != null or i >= args.len) return error.InvalidArguments;
            message = args[i];
            i += 1;
            continue;
        }
        return error.InvalidArguments;
    }

    if (agent_selector == null) return error.InvalidArguments;
    if (message == null) repl = true;
    if (mode == .online and repl) return error.UnsupportedOperation;

    return .{
        .mode = mode,
        .agent_selector = agent_selector.?,
        .message = message,
        .repl = repl,
        .output_mode = output_mode,
    };
}

pub fn writeUsage(writer: anytype) !void {
    try writer.writeAll(USAGE);
}

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn writeSingleTurnResult(writer: anytype, result: SingleTurnResult) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"mode\":");
    try writeJsonString(writer, switch (result.mode) {
        .local => "local",
        .online => "online",
    });
    try writer.writeAll(",\"agent_selector\":");
    try writeJsonString(writer, result.agent_selector);
    try writer.writeAll(",\"resolved_agent_id\":");
    try writeJsonString(writer, result.resolved_agent_id);
    try writer.writeAll(",\"runtime_identity\":");
    try writeJsonString(writer, result.runtime_identity);
    try writer.writeAll(",\"assistant_output\":");
    try writeJsonString(writer, result.assistant_output);
    try writer.writeAll(",\"session_turn_index\":");
    try writer.print("{}", .{result.session_turn_index});
    try writer.writeAll(",\"room_history_count\":");
    try writer.print("{}", .{result.room_history_count});
    try writer.writeByte('}');
    try writer.writeByte('\n');
}

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.MissingHome,
        else => return err,
    };
    defer allocator.free(home);
    return try std.fs.path.join(allocator, &.{ home, ".config", "nullclaw", "credentials.json" });
}

fn renderSingleTurn(
    allocator: std.mem.Allocator,
    parsed: ParsedCli,
    stdout: anytype,
) !void {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    var runner = LocalChatExecutor.init(allocator);
    defer runner.deinit();

    var result = try runner.executeSingleTurn(
        creds_path,
        parsed.agent_selector,
        parsed.message.?,
        requester_impl.requestContextViaIngress,
    );
    defer result.deinit(allocator);

    switch (parsed.output_mode) {
        .text => {
            try stdout.writeAll(result.assistant_output);
            try stdout.writeByte('\n');
        },
        .json => try writeSingleTurnResult(stdout, result),
    }
}

pub fn run(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    _ = stderr;

    if (args.len == 0) {
        try writeUsage(stdout);
        return;
    }

    const parsed = parseCli(args) catch |err| switch (err) {
        error.ShowUsage => {
            try writeUsage(stdout);
            return;
        },
        else => return err,
    };

    if (parsed.repl) return error.UnsupportedOperation;
    if (parsed.mode != .local) return error.UnsupportedOperation;
    if (parsed.message == null) return error.UnsupportedOperation;

    try renderSingleTurn(allocator, parsed, stdout);
}

fn makeCredentialsFixture(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
) !void {
    var creds = setup_mod.Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
    };
    defer creds.deinit(allocator);
    try setup_mod.saveCredentials(allocator, credentials_path, creds);
}

fn makeRuntimeLeaseFixture(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_id: []const u8,
) !void {
    const lease_dir = try runtime_root.leaseDirForCredentialsPath(allocator, credentials_path);
    defer allocator.free(lease_dir);
    try std.fs.cwd().makePath(lease_dir);

    var lease_store = try runtime_root.LeaseStore.init(allocator, lease_dir);
    defer lease_store.deinit();

    var lease = runtime_root.RuntimeLease{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "DEVTEST"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .provider = try allocator.dupe(u8, "openai"),
        .model = try allocator.dupe(u8, "gpt-4.1"),
        .api_key = try allocator.dupe(u8, "test-key"),
        .base_url = try allocator.dupe(u8, "https://api.example.com"),
        .soul = try allocator.dupe(u8, "helpful"),
        .sts = try allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = std.time.milliTimestamp(),
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(allocator);

    _ = try lease_store.save(lease);
}

test "parse chat cli defaults to local mode" {
    const parsed = try parseCli(&.{
        "--agent",   "Cloud Agent",
        "--message", "hello",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expectEqualStrings("Cloud Agent", parsed.agent_selector);
    try std.testing.expectEqualStrings("hello", parsed.message.?);
    try std.testing.expect(!parsed.repl);
    try std.testing.expectEqual(OutputMode.text, parsed.output_mode);
}

test "parse chat cli enables repl when message is omitted" {
    const parsed = try parseCli(&.{
        "--agent", "Cloud Agent",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expect(parsed.repl);
    try std.testing.expect(parsed.message == null);
}

test "parse chat cli rejects online repl without message" {
    try std.testing.expectError(error.UnsupportedOperation, parseCli(&.{
        "--mode",  "online",
        "--agent", "Cloud Agent",
    }));
}

test "run local chat text prints assistant output only" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    var expected_runner = LocalChatExecutor.init(testing.allocator);
    defer expected_runner.deinit();
    var expected_result = try expected_runner.executeSingleTurn(
        creds_path,
        "agent-a",
        "hello local runtime",
        requester_impl.requestContextViaIngress,
    );
    defer expected_result.deinit(testing.allocator);
    const expected = try std.fmt.allocPrint(testing.allocator, "{s}\n", .{expected_result.assistant_output});
    defer testing.allocator.free(expected);

    const previous_home = std.process.getEnvVarOwned(testing.allocator, "HOME") catch null;
    defer {
        if (previous_home) |value| {
            const restore_z = testing.allocator.dupeZ(u8, value) catch unreachable;
            defer testing.allocator.free(restore_z);
            _ = c.setenv("HOME", restore_z.ptr, 1);
            testing.allocator.free(value);
        } else {
            _ = c.unsetenv("HOME");
        }
    }
    const home_z = try testing.allocator.dupeZ(u8, root_dir);
    defer testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(testing.allocator);

    try run(
        testing.allocator,
        &.{ "--agent", "agent-a", "--message", "hello local runtime" },
        stdout_buf.writer(testing.allocator),
        stderr_buf.writer(testing.allocator),
    );

    try testing.expectEqualStrings(expected, stdout_buf.items);
    try testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "run local chat json includes assistant output and metadata" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    var expected_runner = LocalChatExecutor.init(testing.allocator);
    defer expected_runner.deinit();
    var expected_result = try expected_runner.executeSingleTurn(
        creds_path,
        "agent-a",
        "hello json runtime",
        requester_impl.requestContextViaIngress,
    );
    defer expected_result.deinit(testing.allocator);

    const expected_json = try std.fmt.allocPrint(
        testing.allocator,
        "{{\"mode\":\"local\",\"agent_selector\":{f},\"resolved_agent_id\":{f},\"runtime_identity\":{f},\"assistant_output\":{f},\"session_turn_index\":{},\"room_history_count\":{}}}\n",
        .{
            std.json.fmt(expected_result.agent_selector, .{}),
            std.json.fmt(expected_result.resolved_agent_id, .{}),
            std.json.fmt(expected_result.runtime_identity, .{}),
            std.json.fmt(expected_result.assistant_output, .{}),
            expected_result.session_turn_index,
            expected_result.room_history_count,
        },
    );
    defer testing.allocator.free(expected_json);

    const previous_home = std.process.getEnvVarOwned(testing.allocator, "HOME") catch null;
    defer {
        if (previous_home) |value| {
            const restore_z = testing.allocator.dupeZ(u8, value) catch unreachable;
            defer testing.allocator.free(restore_z);
            _ = c.setenv("HOME", restore_z.ptr, 1);
            testing.allocator.free(value);
        } else {
            _ = c.unsetenv("HOME");
        }
    }
    const home_z = try testing.allocator.dupeZ(u8, root_dir);
    defer testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(testing.allocator);

    try run(
        testing.allocator,
        &.{ "--agent", "agent-a", "--message", "hello json runtime", "--json" },
        stdout_buf.writer(testing.allocator),
        stderr_buf.writer(testing.allocator),
    );

    try testing.expectEqualStrings(expected_json, stdout_buf.items);
    try testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}
