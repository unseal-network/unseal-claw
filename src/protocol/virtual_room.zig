//! Virtual room ID helpers for the unseal A2D/D2D protocol.
//!
//! These IDs are used as logical keys for routing to-device messages
//! to the correct session cache entry. They are not real Matrix room IDs.
//!
//! Source of truth: `docs/unseal/a2d-protocol.md`.

const std = @import("std");

/// Generate an A2D virtual room ID: `!a2d_{userDevice}_{agentDevice}:{serverName}`
/// Caller owns returned memory.
pub fn generateA2DVirtualRoomID(
    allocator: std.mem.Allocator,
    user_device: []const u8,
    agent_device: []const u8,
    server_name: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(allocator, "!a2d_{s}_{s}:{s}", .{
        user_device,
        agent_device,
        server_name,
    });
}

/// Generate a D2D virtual room ID: `!d2d_{deviceA}_{deviceB}:{serverName}`
/// Devices are sorted alphabetically to ensure the same ID regardless of call order.
/// Caller owns returned memory.
pub fn generateD2DVirtualRoomID(
    allocator: std.mem.Allocator,
    device_a: []const u8,
    device_b: []const u8,
    server_name: []const u8,
) ![]u8 {
    const first = if (std.mem.order(u8, device_a, device_b) == .lt) device_a else device_b;
    const second = if (std.mem.order(u8, device_a, device_b) == .lt) device_b else device_a;
    return std.fmt.allocPrint(allocator, "!d2d_{s}_{s}:{s}", .{ first, second, server_name });
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "generateA2DVirtualRoomID produces correct format" {
    const room_id = try generateA2DVirtualRoomID(
        std.testing.allocator,
        "USER_DEVICE_123",
        "AGENT_DEVICE_456",
        "example.com",
    );
    defer std.testing.allocator.free(room_id);
    try std.testing.expectEqualStrings("!a2d_USER_DEVICE_123_AGENT_DEVICE_456:example.com", room_id);
}

test "generateD2DVirtualRoomID sorts devices alphabetically" {
    const room_id = try generateD2DVirtualRoomID(
        std.testing.allocator,
        "ZZZ_DEVICE",
        "AAA_DEVICE",
        "example.com",
    );
    defer std.testing.allocator.free(room_id);
    try std.testing.expectEqualStrings("!d2d_AAA_DEVICE_ZZZ_DEVICE:example.com", room_id);
}

test "generateD2DVirtualRoomID maintains order when already sorted" {
    const room_id = try generateD2DVirtualRoomID(
        std.testing.allocator,
        "AAA_DEVICE",
        "ZZZ_DEVICE",
        "example.com",
    );
    defer std.testing.allocator.free(room_id);
    try std.testing.expectEqualStrings("!d2d_AAA_DEVICE_ZZZ_DEVICE:example.com", room_id);
}
