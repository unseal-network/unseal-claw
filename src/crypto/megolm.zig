const std = @import("std");
const c = @cImport({
    @cInclude("olm.h");
});

pub const MegolmError = error{
    MegolmInitFailed,
    MegolmEncryptFailed,
    MegolmDecryptFailed,
    MegolmPickleFailed,
    MegolmUnpickleFailed,
};

/// Outbound Megolm group session for encryption
pub const MegolmOutboundSession = struct {
    ptr: *c.OlmOutboundGroupSession,
    backing: []u8,

    pub fn init(allocator: std.mem.Allocator) !MegolmOutboundSession {
        const size = c.olm_outbound_group_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmOutboundGroupSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_outbound_group_session(ptr);

        const rand_len = c.olm_init_outbound_group_session_random_length(ptr);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const rc = c.olm_init_outbound_group_session(ptr, rand.ptr, rand_len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;

        return MegolmOutboundSession{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: MegolmOutboundSession, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_outbound_group_session(self.ptr);
        allocator.free(self.backing);
    }

    /// Get session key for sharing with other devices (creates inbound session)
    pub fn getSessionKey(self: MegolmOutboundSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_outbound_group_session_key_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_outbound_group_session_key(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;
        return buf;
    }

    /// Get session ID
    pub fn getSessionId(self: MegolmOutboundSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_outbound_group_session_id_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_outbound_group_session_id(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;
        return buf;
    }

    /// Get current message index
    pub fn getMessageIndex(self: MegolmOutboundSession) u32 {
        return c.olm_outbound_group_session_message_index(self.ptr);
    }

    pub fn pickle(self: MegolmOutboundSession, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        const len = c.olm_pickle_outbound_group_session_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_pickle_outbound_group_session(self.ptr, key.ptr, key.len, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmPickleFailed;
        return buf;
    }

    pub fn fromPickle(
        allocator: std.mem.Allocator,
        pickled: []const u8,
        key: []const u8,
    ) !MegolmOutboundSession {
        const size = c.olm_outbound_group_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmOutboundGroupSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_outbound_group_session(ptr);

        // olm_unpickle_outbound_group_session mutates the pickled buffer — work on a copy.
        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_outbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
        return MegolmOutboundSession{ .ptr = ptr, .backing = backing };
    }

    /// Encrypt plaintext. Returns allocated ciphertext.
    pub fn encrypt(self: MegolmOutboundSession, allocator: std.mem.Allocator, plaintext: []const u8) ![]u8 {
        const cipher_len = c.olm_group_encrypt_message_length(self.ptr, plaintext.len);
        const buf = try allocator.alloc(u8, cipher_len);
        errdefer allocator.free(buf);
        const rc = c.olm_group_encrypt(self.ptr, plaintext.ptr, plaintext.len, buf.ptr, cipher_len);
        if (rc == c.olm_error()) return MegolmError.MegolmEncryptFailed;
        return buf;
    }
};

/// Inbound Megolm group session for decryption
pub const MegolmInboundSession = struct {
    ptr: *c.OlmInboundGroupSession,
    backing: []u8,

    pub fn initFromKey(allocator: std.mem.Allocator, session_key: []const u8) !MegolmInboundSession {
        const size = c.olm_inbound_group_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmInboundGroupSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_inbound_group_session(ptr);

        const rc = c.olm_init_inbound_group_session(ptr, session_key.ptr, session_key.len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;

        return MegolmInboundSession{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: MegolmInboundSession, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_inbound_group_session(self.ptr);
        allocator.free(self.backing);
    }

    /// Decrypt ciphertext. Returns allocated plaintext.
    pub fn decrypt(self: MegolmInboundSession, allocator: std.mem.Allocator, ciphertext: []const u8) ![]u8 {
        // Make a mutable copy since olm_group_decrypt may modify the buffer
        const cipher_copy = try allocator.dupe(u8, ciphertext);
        defer allocator.free(cipher_copy);

        const max_plain_len = c.olm_group_decrypt_max_plaintext_length(self.ptr, cipher_copy.ptr, cipher_copy.len);
        if (max_plain_len == c.olm_error()) return MegolmError.MegolmDecryptFailed;

        // Make another copy since the first call may have modified the buffer
        const cipher_copy2 = try allocator.dupe(u8, ciphertext);
        defer allocator.free(cipher_copy2);

        const plain_buf = try allocator.alloc(u8, max_plain_len);
        errdefer allocator.free(plain_buf);

        var message_index: u32 = 0;
        const actual_len = c.olm_group_decrypt(
            self.ptr,
            cipher_copy2.ptr,
            cipher_copy2.len,
            plain_buf.ptr,
            max_plain_len,
            &message_index,
        );
        if (actual_len == c.olm_error()) return MegolmError.MegolmDecryptFailed;

        // Shrink to actual size
        const result = try allocator.dupe(u8, plain_buf[0..actual_len]);
        allocator.free(plain_buf);
        return result;
    }

    /// Get session ID
    pub fn getSessionId(self: MegolmInboundSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_inbound_group_session_id_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_inbound_group_session_id(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;
        return buf;
    }

    pub fn pickle(self: MegolmInboundSession, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        const len = c.olm_pickle_inbound_group_session_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_pickle_inbound_group_session(self.ptr, key.ptr, key.len, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmPickleFailed;
        return buf;
    }

    pub fn fromPickle(
        allocator: std.mem.Allocator,
        pickled: []const u8,
        key: []const u8,
    ) !MegolmInboundSession {
        const size = c.olm_inbound_group_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmInboundGroupSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_inbound_group_session(ptr);

        // olm_unpickle_inbound_group_session mutates the pickled buffer — work on a copy.
        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_inbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
        return MegolmInboundSession{ .ptr = ptr, .backing = backing };
    }
};

// ---------------------------------------------------------------------------
// Tests (require libolm linked — run via: zig test src/crypto/megolm.zig
//   -I vendor/libolm -L /usr/local/lib -lolm)
// ---------------------------------------------------------------------------

test "MegolmOutboundSession: init and encrypt" {
    const session = try MegolmOutboundSession.init(std.testing.allocator);
    defer session.deinit(std.testing.allocator);

    const plaintext = "hello megolm group";
    const ciphertext = try session.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    // Ciphertext should differ from plaintext
    try std.testing.expect(!std.mem.eql(u8, plaintext, ciphertext));
    try std.testing.expect(ciphertext.len > 0);
}

test "MegolmInboundSession: init from session key and decrypt" {
    // Create outbound session (sender side)
    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    // Get session key to share with recipient
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);

    // Create inbound session from key (recipient side)
    const inbound = try MegolmInboundSession.initFromKey(std.testing.allocator, session_key);
    defer inbound.deinit(std.testing.allocator);

    // Encrypt a message
    const plaintext = "secret group message";
    const ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    // Decrypt the message
    const decrypted = try inbound.decrypt(std.testing.allocator, ciphertext);
    defer std.testing.allocator.free(decrypted);

    try std.testing.expectEqualStrings(plaintext, decrypted);
}

test "Megolm: multiple messages in order" {
    // Create outbound session
    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    // Get session key and create inbound session
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);

    const inbound = try MegolmInboundSession.initFromKey(std.testing.allocator, session_key);
    defer inbound.deinit(std.testing.allocator);

    // Encrypt multiple messages
    const messages = [_][]const u8{
        "first message",
        "second message",
        "third message",
    };

    var ciphertexts: [messages.len][]u8 = undefined;
    for (messages, 0..) |msg, i| {
        ciphertexts[i] = try outbound.encrypt(std.testing.allocator, msg);
    }
    defer for (ciphertexts) |ct| {
        std.testing.allocator.free(ct);
    };

    // Decrypt messages in order
    for (messages, ciphertexts) |expected, ct| {
        const decrypted = try inbound.decrypt(std.testing.allocator, ct);
        defer std.testing.allocator.free(decrypted);
        try std.testing.expectEqualStrings(expected, decrypted);
    }
}

test "MegolmOutboundSession: getSessionId returns consistent ID" {
    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);

    try std.testing.expect(session_id.len > 0);
}

test "MegolmInboundSession: getSessionId matches outbound" {
    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);

    const inbound = try MegolmInboundSession.initFromKey(std.testing.allocator, session_key);
    defer inbound.deinit(std.testing.allocator);

    const outbound_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(outbound_id);

    const inbound_id = try inbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(inbound_id);

    try std.testing.expectEqualStrings(outbound_id, inbound_id);
}

test "MegolmOutboundSession: message index increments" {
    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    // Initial index should be 0
    try std.testing.expectEqual(@as(u32, 0), outbound.getMessageIndex());

    // Encrypt first message
    const ct1 = try outbound.encrypt(std.testing.allocator, "msg1");
    defer std.testing.allocator.free(ct1);

    // Index should now be 1
    try std.testing.expectEqual(@as(u32, 1), outbound.getMessageIndex());

    // Encrypt second message
    const ct2 = try outbound.encrypt(std.testing.allocator, "msg2");
    defer std.testing.allocator.free(ct2);

    // Index should now be 2
    try std.testing.expectEqual(@as(u32, 2), outbound.getMessageIndex());
}

test "MegolmOutboundSession: pickle/fromPickle round-trip" {
    const pickle_key = "test_pickling_key_32bytes_long!!";

    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    const pickled = try outbound.pickle(std.testing.allocator, pickle_key);
    defer std.testing.allocator.free(pickled);

    const restored = try MegolmOutboundSession.fromPickle(std.testing.allocator, pickled, pickle_key);
    defer restored.deinit(std.testing.allocator);

    const outbound_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(outbound_id);
    const restored_id = try restored.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(restored_id);
    try std.testing.expectEqualStrings(outbound_id, restored_id);

    const plaintext = "hello from pickled outbound session";
    const ciphertext = try restored.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);
    try std.testing.expect(ciphertext.len > 0);
}

test "MegolmInboundSession: pickle/fromPickle round-trip" {
    const pickle_key = "test_pickling_key_32bytes_long!!";

    const outbound = try MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);

    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);

    const inbound = try MegolmInboundSession.initFromKey(std.testing.allocator, session_key);
    defer inbound.deinit(std.testing.allocator);

    const pickled = try inbound.pickle(std.testing.allocator, pickle_key);
    defer std.testing.allocator.free(pickled);

    const restored = try MegolmInboundSession.fromPickle(std.testing.allocator, pickled, pickle_key);
    defer restored.deinit(std.testing.allocator);

    const outbound_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(outbound_id);
    const restored_id = try restored.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(restored_id);
    try std.testing.expectEqualStrings(outbound_id, restored_id);

    const plaintext = "hello from pickled inbound session";
    const ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    const decrypted = try restored.decrypt(std.testing.allocator, ciphertext);
    defer std.testing.allocator.free(decrypted);
    try std.testing.expectEqualStrings(plaintext, decrypted);
}
