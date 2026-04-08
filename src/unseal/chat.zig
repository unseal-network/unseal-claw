const std = @import("std");
const chat_models = @import("runtime/chat_models.zig");

pub const ChatMode = chat_models.ChatMode;
pub const OutputMode = chat_models.OutputMode;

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

pub fn run(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    _ = allocator;
    _ = stderr;

    if (args.len == 0) {
        try writeUsage(stdout);
        return;
    }

    _ = parseCli(args) catch |err| switch (err) {
        error.ShowUsage => {
            try writeUsage(stdout);
            return;
        },
        else => return err,
    };

    return error.NotImplemented;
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
