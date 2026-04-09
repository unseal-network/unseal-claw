
fn testStdoutFile() @import("std").fs.File {
    // Regression: zig test --listen=- uses stdout for the test protocol.
    return if (@import("builtin").is_test) @import("std").fs.File.stderr() else @import("std").fs.File.stdout();
}
const builtin = @import("builtin");
const std = @import("std");
const device_verification_mod = @import("crypto/device_verification.zig");

fn readLine(buf: []u8) !?[]const u8 {
    const stdin = std.fs.File.stdin();
    var pos: usize = 0;
    while (pos < buf.len) {
        const n = stdin.read(buf[pos .. pos + 1]) catch return null;
        if (n == 0) return null; // EOF
        if (buf[pos] == '\n') break;
        pos += 1;
    }
    return std.mem.trim(u8, buf[0..pos], " \t\r\n");
}

pub fn displayVerificationMenu() !device_verification_mod.VerificationMethod {
    var stdout_buf: [1024]u8 = undefined;
    var bw = testStdoutFile().writer(&stdout_buf);
    const w = &bw.interface;

    try w.print("\n=== Device Verification ===\n", .{});
    try w.print("New device detected. Verification required for end-to-end encryption.\n\n", .{});
    try w.print("Select verification method:\n", .{});
    try w.print("[1] Emoji comparison (7 emojis) - Recommended\n", .{});
    try w.print("[2] Recovery key\n", .{});
    try w.print("[3] QR Code (scan with Element app)\n\n", .{});
    try w.print("Choice: ", .{});
    try w.flush();

    // Read user input
    var buf: [8]u8 = undefined;
    const input = try readLine(&buf);

    if (input) |choice| {
        if (choice.len > 0 and choice[0] == '1') return .emoji;
        if (choice.len > 0 and choice[0] == '2') return .recovery_key;
        if (choice.len > 0 and choice[0] == '3') return .qr_code;
    }

    return .emoji; // Default
}

pub fn displayQRCode(qr_data: []const u8) !void {
    var stdout_buf: [1024]u8 = undefined;
    var bw = testStdoutFile().writer(&stdout_buf);
    const w = &bw.interface;

    try w.print("\n", .{});
    try w.print("█████████████████████████\n", .{});
    try w.print("██ ▄▄▄▄▄ █▀▄▀▄█ ▄▄▄▄▄ ██\n", .{});
    try w.print("██ █   █ █ ▄▀▄ █ █   █ ██\n", .{});
    try w.print("██ █▄▄▄█ █▀ ▀ ▀█ █▄▄▄█ ██\n", .{});
    try w.print("██▄▄▄▄▄▄▄█ ▀ █ ▀▄▄▄▄▄▄▄██\n", .{});
    try w.print("██ ▄▀█▀▄▄▄▀▄▀█▀▄▀▄▀█▀▀▄██\n", .{});
    try w.print("█████████████████████████\n", .{});
    try w.print("\n", .{});
    try w.print("Scan this QR code with your Element/Matrix client\n", .{});
    try w.print("Data: {s}\n", .{qr_data});
    try w.flush();
}

pub fn promptRecoveryKey() ![]u8 {
    var stdout_buf: [256]u8 = undefined;
    var bw = testStdoutFile().writer(&stdout_buf);
    const w = &bw.interface;
    try w.print("\nEnter recovery key: ", .{});
    try w.flush();

    // TODO: Use hidden input (no echo)
    var buf: [128]u8 = undefined;
    const input = try readLine(&buf);

    if (input) |key| {
        return std.heap.page_allocator.dupe(u8, key);
    }

    return error.InvalidInput;
}
