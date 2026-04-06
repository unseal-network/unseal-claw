//! Temporary compile shim for the deferred key manager migration.
//!
//! The real Matrix crypto key manager has not been moved under `src/unseal/`
//! yet. This shim preserves the daemon's type surface so the migrated
//! `src/unseal/matrix/daemon.zig` can compile in place before runtime wiring
//! switches over.

const std = @import("std");
const client_mod = @import("client.zig");

pub const PendingA2DEvent = struct {
    sender_key: []u8,
    session_id: []u8,
    sender: []u8,
    sender_device: []u8,
    content_json: []u8,

    pub fn deinit(self: PendingA2DEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_key);
        allocator.free(self.session_id);
        allocator.free(self.sender);
        allocator.free(self.sender_device);
        allocator.free(self.content_json);
    }
};

pub const StoredKeyInfo = struct {
    room_id: []u8,
    session_id: []u8,
    sender_key: []u8,

    pub fn deinit(self: StoredKeyInfo, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.session_id);
        allocator.free(self.sender_key);
    }
};

pub const KeyManager = struct {
    pending_a2d: std.ArrayListUnmanaged(PendingA2DEvent) = .empty,

    pub fn persistToStore(self: *KeyManager) !void {
        _ = self;
        return error.NotSupported;
    }

    pub fn replenishOTK(self: *KeyManager, otk_counts: client_mod.OtkCounts) !void {
        _ = self;
        _ = otk_counts;
        return error.NotSupported;
    }

    pub fn olmDecryptToDevice(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_key: []const u8,
        ciphertext_json: []const u8,
    ) ![]u8 {
        _ = self;
        _ = allocator;
        _ = sender_key;
        _ = ciphertext_json;
        return error.NotSupported;
    }

    pub fn storeMegolmInboundFromRoomKey(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
        sender_key: []const u8,
        room_key_content_json: []const u8,
    ) !StoredKeyInfo {
        _ = self;
        _ = allocator;
        _ = sender_device_id;
        _ = sender_key;
        _ = room_key_content_json;
        return error.NotSupported;
    }

    pub fn retryPendingA2D(
        self: *KeyManager,
        sender_key: []const u8,
        session_id: []const u8,
    ) ![]PendingA2DEvent {
        _ = self;
        _ = sender_key;
        _ = session_id;
        return error.NotSupported;
    }

    pub fn megolmDecryptA2D(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
        session_id: []const u8,
        sender_key: []const u8,
        ciphertext: []const u8,
    ) !?[]u8 {
        _ = self;
        _ = allocator;
        _ = sender_device_id;
        _ = session_id;
        _ = sender_key;
        _ = ciphertext;
        return error.NotSupported;
    }

    pub fn megolmDecryptRoomEvent(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        session_id: []const u8,
        sender_key: []const u8,
        ciphertext: []const u8,
    ) !?[]u8 {
        _ = self;
        _ = allocator;
        _ = room_id;
        _ = session_id;
        _ = sender_key;
        _ = ciphertext;
        return error.NotSupported;
    }
};

test "key_manager_shim methods fail explicitly" {
    var key_manager = KeyManager{};
    defer key_manager.pending_a2d.deinit(std.testing.allocator);

    try std.testing.expectError(error.NotSupported, key_manager.persistToStore());
    try std.testing.expectError(error.NotSupported, key_manager.replenishOTK(.{}));
    try std.testing.expectError(error.NotSupported, key_manager.olmDecryptToDevice(
        std.testing.allocator,
        "sender",
        "{}",
    ));
    try std.testing.expectError(error.NotSupported, key_manager.storeMegolmInboundFromRoomKey(
        std.testing.allocator,
        "device",
        "sender",
        "{}",
    ));
    try std.testing.expectError(error.NotSupported, key_manager.retryPendingA2D("sender", "session"));
    try std.testing.expectError(error.NotSupported, key_manager.megolmDecryptA2D(
        std.testing.allocator,
        "device",
        "session",
        "sender",
        "ciphertext",
    ));
    try std.testing.expectError(error.NotSupported, key_manager.megolmDecryptRoomEvent(
        std.testing.allocator,
        "!room:id",
        "session",
        "sender",
        "ciphertext",
    ));
}
