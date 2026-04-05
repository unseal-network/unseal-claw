const std = @import("std");
const device_verification_mod = @import("../crypto/device_verification.zig");

pub fn displayVerificationMenu() !device_verification_mod.VerificationMethod {
    const stdout = std.io.getStdOut().writer();

    try stdout.print("\n=== Device Verification ===\n", .{});
    try stdout.print("New device detected. Verification required for end-to-end encryption.\n\n", .{});
    try stdout.print("Select verification method:\n", .{});
    try stdout.print("[1] QR Code (scan with Element app) - Recommended\n", .{});
    try stdout.print("[2] Emoji comparison (7 emojis)\n", .{});
    try stdout.print("[3] Recovery key\n\n", .{});
    try stdout.print("Choice: ", .{});

    // Read user input
    var buf: [8]u8 = undefined;
    const stdin = std.io.getStdIn().reader();
    const input = try stdin.readUntilDelimiterOrEof(&buf, '\n');

    if (input) |choice| {
        if (choice.len > 0 and choice[0] == '1') return .qr_code;
        if (choice.len > 0 and choice[0] == '2') return .emoji;
        if (choice.len > 0 and choice[0] == '3') return .recovery_key;
    }

    return .qr_code; // Default
}

pub fn displayQRCode(qr_data: []const u8) !void {
    const stdout = std.io.getStdOut().writer();

    try stdout.print("\n", .{});
    try stdout.print("█████████████████████████\n", .{});
    try stdout.print("██ ▄▄▄▄▄ █▀▄▀▄█ ▄▄▄▄▄ ██\n", .{});
    try stdout.print("██ █   █ █ ▄▀▄ █ █   █ ██\n", .{});
    try stdout.print("██ █▄▄▄█ █▀ ▀ ▀█ █▄▄▄█ ██\n", .{});
    try stdout.print("██▄▄▄▄▄▄▄█ ▀ █ ▀▄▄▄▄▄▄▄██\n", .{});
    try stdout.print("██ ▄▀█▀▄▄▄▀▄▀█▀▄▀▄▀█▀▀▄██\n", .{});
    try stdout.print("█████████████████████████\n", .{});
    try stdout.print("\n", .{});
    try stdout.print("Scan this QR code with your Element/Matrix client\n", .{});
    try stdout.print("Data: {s}\n", .{qr_data});
}

pub fn promptRecoveryKey() ![]u8 {
    const stdout = std.io.getStdOut().writer();
    try stdout.print("\nEnter recovery key: ", .{});

    // TODO: Use hidden input (no echo)
    var buf: [128]u8 = undefined;
    const stdin = std.io.getStdIn().reader();
    const input = try stdin.readUntilDelimiterOrEof(&buf, '\n');

    if (input) |key| {
        return std.heap.page_allocator.dupe(u8, std.mem.trim(u8, key, " \n\r"));
    }

    return error.InvalidInput;
}
