const std = @import("std");
const std_compat = @import("compat");

const DEBUG_LOG_FILE = "unseal-verify-debug.log";
const UNSEAL_VERIFY_DEV_MODE = false;

pub fn verificationDebugEnabled(debug_verify: bool) bool {
    return debug_verify or UNSEAL_VERIFY_DEV_MODE;
}

pub fn emitVerificationDebug(debug_verify: bool, line: []const u8) void {
    if (!verificationDebugEnabled(debug_verify)) return;

    emitVerificationDebugToDir(std_compat.fs.cwd(), debug_verify, line);
}

pub fn emitVerificationDebugToDir(dir: std.fs.Dir, debug_verify: bool, line: []const u8) void {
    if (!verificationDebugEnabled(debug_verify)) return;
    writeVerificationDebugLine(dir, line);
}

fn writeVerificationDebugLine(dir: std.fs.Dir, line: []const u8) void {
    var stderr_buf: [1024]u8 = undefined;
    var bw = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &bw.interface;
    stderr.print("{s}\n", .{line}) catch {};
    stderr.flush() catch {};

    const file = dir.createFile(DEBUG_LOG_FILE, .{ .truncate = false }) catch return;
    defer file.close();
    file.seekFromEnd(0) catch return;
    file.writeAll(line) catch {};
    file.writeAll("\n") catch {};
}

pub fn logVerificationCheckpoint(debug_verify: bool, comptime fmt: []const u8, args: anytype) void {
    if (!verificationDebugEnabled(debug_verify)) return;

    var line_buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&line_buf, fmt, args) catch return;
    emitVerificationDebug(debug_verify, line);
}

test "verification debug stays off unless explicitly enabled" {
    try std.testing.expect(!verificationDebugEnabled(false));
}

test "emitVerificationDebugToDir writes fixed log file without cwd mutation" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    emitVerificationDebugToDir(tmp.dir, true, "role=initiator");
    emitVerificationDebugToDir(tmp.dir, true, "negotiated=emoji");

    const file = try tmp.dir.openFile(DEBUG_LOG_FILE, .{});
    defer file.close();

    const contents = try file.readToEndAlloc(std.testing.allocator, 4096);
    defer std.testing.allocator.free(contents);

    try std.testing.expect(std.mem.indexOf(u8, contents, "role=initiator") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "negotiated=emoji") != null);
}

test "emitVerificationDebugToDir is no-op when disabled" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    emitVerificationDebugToDir(tmp.dir, false, "ignored");

    const maybe_file = tmp.dir.openFile(DEBUG_LOG_FILE, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer maybe_file.close();
    return error.ExpectedNoDebugLogFile;
}
