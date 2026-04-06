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

        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: MegolmOutboundSession, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_outbound_group_session(self.ptr);
        allocator.free(self.backing);
    }

    pub fn getSessionKey(self: MegolmOutboundSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_outbound_group_session_key_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_outbound_group_session_key(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;
        return buf;
    }

    pub fn getSessionId(self: MegolmOutboundSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_outbound_group_session_id_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_outbound_group_session_id(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return MegolmError.MegolmInitFailed;
        return buf;
    }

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

        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_outbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn encrypt(self: MegolmOutboundSession, allocator: std.mem.Allocator, plaintext: []const u8) ![]u8 {
        const cipher_len = c.olm_group_encrypt_message_length(self.ptr, plaintext.len);
        const buf = try allocator.alloc(u8, cipher_len);
        errdefer allocator.free(buf);
        const rc = c.olm_group_encrypt(self.ptr, plaintext.ptr, plaintext.len, buf.ptr, cipher_len);
        if (rc == c.olm_error()) return MegolmError.MegolmEncryptFailed;
        return buf;
    }
};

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

        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: MegolmInboundSession, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_inbound_group_session(self.ptr);
        allocator.free(self.backing);
    }

    pub fn decrypt(self: MegolmInboundSession, allocator: std.mem.Allocator, ciphertext: []const u8) ![]u8 {
        const cipher_copy = try allocator.dupe(u8, ciphertext);
        defer allocator.free(cipher_copy);

        const max_plain_len = c.olm_group_decrypt_max_plaintext_length(self.ptr, cipher_copy.ptr, cipher_copy.len);
        if (max_plain_len == c.olm_error()) return MegolmError.MegolmDecryptFailed;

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

        const result = try allocator.dupe(u8, plain_buf[0..actual_len]);
        allocator.free(plain_buf);
        return result;
    }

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

        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_inbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
        return .{ .ptr = ptr, .backing = backing };
    }
};
