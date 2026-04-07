const std = @import("std");
const c = @cImport({
    @cInclude("olm.h");
    @cInclude("olm/sas.h");
});

pub const OlmError = error{
    OlmInitFailed,
    OlmEncryptFailed,
    OlmDecryptFailed,
    OlmPickleFailed,
    OlmUnpickleFailed,
};

pub const OlmAccount = struct {
    ptr: *c.OlmAccount,
    backing: []u8,

    pub fn init(allocator: std.mem.Allocator) !OlmAccount {
        const size = c.olm_account_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmAccount = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_account(ptr);

        const rand_len = c.olm_create_account_random_length(ptr);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const rc = c.olm_create_account(ptr, rand.ptr, rand_len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;

        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: OlmAccount, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_account(self.ptr);
        allocator.free(self.backing);
    }

    pub fn identityKeys(self: OlmAccount, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_account_identity_keys_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_account_identity_keys(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return buf;
    }

    pub fn generateOneTimeKeys(self: OlmAccount, allocator: std.mem.Allocator, count: usize) !void {
        const rand_len = c.olm_account_generate_one_time_keys_random_length(self.ptr, count);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const rc = c.olm_account_generate_one_time_keys(self.ptr, count, rand.ptr, rand_len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
    }

    pub fn oneTimeKeys(self: OlmAccount, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_account_one_time_keys_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_account_one_time_keys(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return buf;
    }

    pub fn markOneTimeKeysAsPublished(self: OlmAccount) void {
        _ = c.olm_account_mark_keys_as_published(self.ptr);
    }

    pub fn pickle(self: OlmAccount, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        const len = c.olm_pickle_account_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_pickle_account(self.ptr, key.ptr, key.len, buf.ptr, len);
        if (rc == c.olm_error()) return OlmError.OlmPickleFailed;
        return buf;
    }

    pub fn fromPickle(
        allocator: std.mem.Allocator,
        pickled: []const u8,
        key: []const u8,
    ) !OlmAccount {
        const size = c.olm_account_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmAccount = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_account(ptr);

        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_account(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmUnpickleFailed;
        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn sign(self: OlmAccount, allocator: std.mem.Allocator, message: []const u8) ![]u8 {
        const sig_len = c.olm_account_signature_length(self.ptr);
        const buf = try allocator.alloc(u8, sig_len);
        errdefer allocator.free(buf);
        const rc = c.olm_account_sign(self.ptr, message.ptr, message.len, buf.ptr, sig_len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return buf;
    }
};

pub const MessageType = enum(usize) {
    pre_key = 0,
    message = 1,
};

pub const CipherMessage = struct {
    msg_type: MessageType,
    body: []u8,
};

pub const OlmSession = struct {
    ptr: *c.OlmSession,
    backing: []u8,

    pub fn initOutbound(
        allocator: std.mem.Allocator,
        account: OlmAccount,
        their_identity_key: []const u8,
        their_one_time_key: []const u8,
    ) !OlmSession {
        const size = c.olm_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_session(ptr);

        const rand_len = c.olm_create_outbound_session_random_length(ptr);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const rc = c.olm_create_outbound_session(
            ptr,
            account.ptr,
            their_identity_key.ptr,
            their_identity_key.len,
            their_one_time_key.ptr,
            their_one_time_key.len,
            rand.ptr,
            rand_len,
        );
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;

        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn initInbound(
        allocator: std.mem.Allocator,
        account: OlmAccount,
        message: CipherMessage,
    ) !OlmSession {
        const size = c.olm_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_session(ptr);

        const msg_copy = try allocator.dupe(u8, message.body);
        defer allocator.free(msg_copy);

        const rc = c.olm_create_inbound_session(ptr, account.ptr, msg_copy.ptr, msg_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn deinit(self: OlmSession, allocator: std.mem.Allocator) void {
        _ = c.olm_clear_session(self.ptr);
        allocator.free(self.backing);
    }

    pub fn pickle(self: OlmSession, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        const len = c.olm_pickle_session_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_pickle_session(self.ptr, key.ptr, key.len, buf.ptr, len);
        if (rc == c.olm_error()) return OlmError.OlmPickleFailed;
        return buf;
    }

    pub fn fromPickle(
        allocator: std.mem.Allocator,
        pickled: []const u8,
        key: []const u8,
    ) !OlmSession {
        const size = c.olm_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_session(ptr);

        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmUnpickleFailed;
        return .{ .ptr = ptr, .backing = backing };
    }

    pub fn getSessionId(self: OlmSession, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_session_id_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_session_id(self.ptr, buf.ptr, len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return buf;
    }

    pub fn encrypt(self: OlmSession, allocator: std.mem.Allocator, plaintext: []const u8) !CipherMessage {
        const rand_len = c.olm_encrypt_random_length(self.ptr);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const cipher_len = c.olm_encrypt_message_length(self.ptr, plaintext.len);
        const cipher_buf = try allocator.alloc(u8, cipher_len);
        errdefer allocator.free(cipher_buf);

        const msg_type_int = c.olm_encrypt_message_type(self.ptr);
        const rc = c.olm_encrypt(
            self.ptr,
            plaintext.ptr,
            plaintext.len,
            rand.ptr,
            rand_len,
            cipher_buf.ptr,
            cipher_len,
        );
        if (rc == c.olm_error()) return OlmError.OlmEncryptFailed;

        return .{
            .msg_type = @enumFromInt(msg_type_int),
            .body = cipher_buf,
        };
    }

    pub fn decrypt(self: OlmSession, allocator: std.mem.Allocator, message: CipherMessage) ![]u8 {
        const msg_copy = try allocator.dupe(u8, message.body);
        defer allocator.free(msg_copy);

        const plain_len = c.olm_decrypt_max_plaintext_length(
            self.ptr,
            @intFromEnum(message.msg_type),
            msg_copy.ptr,
            msg_copy.len,
        );
        if (plain_len == c.olm_error()) return OlmError.OlmDecryptFailed;

        const msg_copy2 = try allocator.dupe(u8, message.body);
        defer allocator.free(msg_copy2);

        const plain_buf = try allocator.alloc(u8, plain_len);
        errdefer allocator.free(plain_buf);

        const actual_len = c.olm_decrypt(
            self.ptr,
            @intFromEnum(message.msg_type),
            msg_copy2.ptr,
            msg_copy2.len,
            plain_buf.ptr,
            plain_len,
        );
        if (actual_len == c.olm_error()) return OlmError.OlmDecryptFailed;

        const result = try allocator.dupe(u8, plain_buf[0..actual_len]);
        allocator.free(plain_buf);
        return result;
    }
};

// ---------------------------------------------------------------------------
// SAS ephemeral key pair (X25519 for SAS key agreement)
// ---------------------------------------------------------------------------

pub const SasKeyPair = struct {
    allocator: std.mem.Allocator,
    ptr: *c.OlmSAS,
    backing: []u8,

    pub fn generate(allocator: std.mem.Allocator) !SasKeyPair {
        const size = c.olm_sas_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);

        const ptr: *c.OlmSAS = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_sas(ptr);

        const rand_len = c.olm_create_sas_random_length(ptr);
        const rand = try allocator.alloc(u8, rand_len);
        defer allocator.free(rand);
        std.crypto.random.bytes(rand);

        const rc = c.olm_create_sas(ptr, rand.ptr, rand_len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;

        return .{
            .allocator = allocator,
            .ptr = ptr,
            .backing = backing,
        };
    }

    pub fn deinit(self: *SasKeyPair) void {
        _ = c.olm_clear_sas(self.ptr);
        self.allocator.free(self.backing);
        self.* = undefined;
    }

    pub fn publicKeyBase64(self: *SasKeyPair, allocator: std.mem.Allocator) ![]u8 {
        const len = c.olm_sas_pubkey_length(self.ptr);
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const rc = c.olm_sas_get_pubkey(self.ptr, buf.ptr, buf.len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return buf;
    }

    fn setTheirKey(self: *SasKeyPair, their_public_b64: []const u8) !void {
        const key_copy = try self.allocator.dupe(u8, their_public_b64);
        defer self.allocator.free(key_copy);
        const rc = c.olm_sas_set_their_key(self.ptr, key_copy.ptr, key_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
    }

    pub fn generateBytes(
        self: *SasKeyPair,
        allocator: std.mem.Allocator,
        their_public_b64: []const u8,
        info: []const u8,
        output_len: usize,
    ) ![]u8 {
        try self.setTheirKey(their_public_b64);
        const output = try allocator.alloc(u8, output_len);
        errdefer allocator.free(output);
        const rc = c.olm_sas_generate_bytes(self.ptr, info.ptr, info.len, output.ptr, output.len);
        if (rc == c.olm_error()) return OlmError.OlmInitFailed;
        return output;
    }

    pub fn calculateMac(
        self: *SasKeyPair,
        allocator: std.mem.Allocator,
        their_public_b64: []const u8,
        mac_method: []const u8,
        input: []const u8,
        info: []const u8,
    ) ![]u8 {
        try self.setTheirKey(their_public_b64);
        const mac_len = c.olm_sas_mac_length(self.ptr);
        const output = try allocator.alloc(u8, mac_len);
        errdefer allocator.free(output);

        const rc = if (std.mem.eql(u8, mac_method, "hkdf-hmac-sha256.v2") or
            std.mem.eql(u8, mac_method, "org.matrix.msc3783.hkdf-hmac-sha256"))
            c.olm_sas_calculate_mac_fixed_base64(
                self.ptr,
                input.ptr,
                input.len,
                info.ptr,
                info.len,
                output.ptr,
                output.len,
            )
        else if (std.mem.eql(u8, mac_method, "hkdf-hmac-sha256"))
            c.olm_sas_calculate_mac_long_kdf(
                self.ptr,
                input.ptr,
                input.len,
                info.ptr,
                info.len,
                output.ptr,
                output.len,
            )
        else
            c.olm_error();

        if (rc == c.olm_error()) {
            allocator.free(output);
            return error.NoSupportedMac;
        }
        return output;
    }
};

pub fn extractCurve25519Key(json: []const u8) []const u8 {
    const marker = "\"curve25519\":\"";
    const start = std.mem.indexOf(u8, json, marker) orelse return "";
    const key_start = start + marker.len;
    const key_end = std.mem.indexOfPos(u8, json, key_start, "\"") orelse return "";
    return json[key_start..key_end];
}

pub fn extractOneTimeKey(json: []const u8) []const u8 {
    const marker = "\"curve25519\":{\"";
    const start = std.mem.indexOf(u8, json, marker) orelse return "";
    var pos = start + marker.len;
    pos = std.mem.indexOfPos(u8, json, pos, "\":\"") orelse return "";
    pos += 3;
    const key_end = std.mem.indexOfPos(u8, json, pos, "\"") orelse return "";
    return json[pos..key_end];
}
