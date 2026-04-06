const std = @import("std");
const c = @cImport({
    @cInclude("olm.h");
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

        return OlmAccount{ .ptr = ptr, .backing = backing };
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

    pub fn fromPickle(allocator: std.mem.Allocator, pickled: []const u8, key: []const u8) !OlmAccount {
        const size = c.olm_account_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmAccount = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_account(ptr);

        // olm_unpickle_account mutates the pickled buffer — work on a copy.
        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_account(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmUnpickleFailed;
        return OlmAccount{ .ptr = ptr, .backing = backing };
    }

    /// Sign `message` with the account's Ed25519 identity key using libolm's
    /// `olm_account_sign`.  Returns a base64-encoded (no-padding) signature.
    /// The caller owns the returned slice and must free it.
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
    body: []u8, // owned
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

        return OlmSession{ .ptr = ptr, .backing = backing };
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
        return OlmSession{ .ptr = ptr, .backing = backing };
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

    pub fn fromPickle(allocator: std.mem.Allocator, pickled: []const u8, key: []const u8) !OlmSession {
        const size = c.olm_session_size();
        const backing = try allocator.alloc(u8, size);
        errdefer allocator.free(backing);
        const ptr: *c.OlmSession = @ptrCast(@alignCast(backing.ptr));
        _ = c.olm_session(ptr);

        // olm_unpickle_session mutates the pickled buffer — work on a copy.
        const pickled_copy = try allocator.dupe(u8, pickled);
        defer allocator.free(pickled_copy);

        const rc = c.olm_unpickle_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
        if (rc == c.olm_error()) return OlmError.OlmUnpickleFailed;
        return OlmSession{ .ptr = ptr, .backing = backing };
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

        return CipherMessage{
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
        // plain_buf is max-sized; shrink to actual size so caller can safely free.
        const result = try allocator.dupe(u8, plain_buf[0..actual_len]);
        allocator.free(plain_buf); // errdefer won't fire since no error after this
        return result;
    }
};

// ---------------------------------------------------------------------------
// SAS ephemeral key pair (X25519 for SAS key agreement)
// ---------------------------------------------------------------------------

/// An ephemeral Curve25519 key pair used for SAS key agreement.
/// The public key is base64-encoded (no padding, standard alphabet) for
/// inclusion in m.key.verification.key to-device messages.
pub const SasKeyPair = struct {
    secret: [std.crypto.dh.X25519.secret_length]u8,
    public: [std.crypto.dh.X25519.public_length]u8,

    pub fn generate() SasKeyPair {
        const kp = std.crypto.dh.X25519.KeyPair.generate();
        return SasKeyPair{
            .secret = kp.secret_key,
            .public = kp.public_key,
        };
    }

    /// Return the public key as base64-encoded (no padding) string.
    /// Caller owns the returned slice.
    pub fn publicKeyBase64(self: SasKeyPair, allocator: std.mem.Allocator) ![]u8 {
        const enc = std.base64.standard_no_pad.Encoder;
        const len = enc.calcSize(self.public.len);
        const buf = try allocator.alloc(u8, len);
        _ = enc.encode(buf, &self.public);
        return buf;
    }

    /// Perform X25519 ECDH with `their_public_b64` (base64, no padding).
    /// Returns the 32-byte shared secret.
    pub fn ecdh(self: SasKeyPair, their_public_b64: []const u8) ![32]u8 {
        const dec = std.base64.standard_no_pad.Decoder;
        var their_pub: [std.crypto.dh.X25519.public_length]u8 = undefined;
        try dec.decode(&their_pub, their_public_b64);
        return try std.crypto.dh.X25519.scalarmult(self.secret, their_pub);
    }
};

// ---------------------------------------------------------------------------
// JSON key extraction helpers
// ---------------------------------------------------------------------------

/// Extract curve25519 identity key from {"curve25519":"<key>","ed25519":"..."} JSON
pub fn extractCurve25519Key(json: []const u8) []const u8 {
    const marker = "\"curve25519\":\"";
    const start = std.mem.indexOf(u8, json, marker) orelse return "";
    const key_start = start + marker.len;
    const key_end = std.mem.indexOfPos(u8, json, key_start, "\"") orelse return "";
    return json[key_start..key_end];
}

/// Extract first one-time key from {"curve25519":{"KEYID":"<key>"}} JSON
pub fn extractOneTimeKey(json: []const u8) []const u8 {
    const marker = "\"curve25519\":{\"";
    const start = std.mem.indexOf(u8, json, marker) orelse return "";
    var pos = start + marker.len;
    pos = std.mem.indexOfPos(u8, json, pos, "\":\"") orelse return "";
    pos += 3;
    const key_end = std.mem.indexOfPos(u8, json, pos, "\"") orelse return "";
    return json[pos..key_end];
}

// ---------------------------------------------------------------------------
// Tests (require libolm linked — run via: zig test src/crypto/olm.zig
//   -I vendor/libolm -L /usr/local/lib -lolm)
// ---------------------------------------------------------------------------

test "OlmAccount: create and get identity keys" {
    const account = try OlmAccount.init(std.testing.allocator);
    defer account.deinit(std.testing.allocator);
    const keys = try account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(keys);
    try std.testing.expect(std.mem.startsWith(u8, keys, "{"));
    try std.testing.expect(std.mem.indexOf(u8, keys, "curve25519") != null);
}

test "OlmAccount: generate one-time keys" {
    const account = try OlmAccount.init(std.testing.allocator);
    defer account.deinit(std.testing.allocator);
    try account.generateOneTimeKeys(std.testing.allocator, 5);
    const otkeys = try account.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(otkeys);
    try std.testing.expect(otkeys.len > 0);
}

test "Olm session: encrypt and decrypt round-trip" {
    const alice = try OlmAccount.init(std.testing.allocator);
    defer alice.deinit(std.testing.allocator);
    const bob = try OlmAccount.init(std.testing.allocator);
    defer bob.deinit(std.testing.allocator);

    try bob.generateOneTimeKeys(std.testing.allocator, 1);

    const bob_id_keys_json = try bob.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(bob_id_keys_json);
    const bob_otkeys_json = try bob.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(bob_otkeys_json);

    const bob_id_key = extractCurve25519Key(bob_id_keys_json);
    const bob_ot_key = extractOneTimeKey(bob_otkeys_json);

    const session = try OlmSession.initOutbound(
        std.testing.allocator,
        alice,
        bob_id_key,
        bob_ot_key,
    );
    defer session.deinit(std.testing.allocator);

    const plaintext = "hello unseal-unit";
    const ciphertext = try session.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext.body);

    const inbound = try OlmSession.initInbound(
        std.testing.allocator,
        bob,
        ciphertext,
    );
    defer inbound.deinit(std.testing.allocator);

    const decrypted = try inbound.decrypt(std.testing.allocator, ciphertext);
    defer std.testing.allocator.free(decrypted);
    try std.testing.expectEqualStrings(plaintext, decrypted);
}

test "OlmAccount: pickle/fromPickle round-trip" {
    const pickle_key = "test_pickling_key_32bytes_long!!";

    // Create and pickle an account
    const account = try OlmAccount.init(std.testing.allocator);
    defer account.deinit(std.testing.allocator);

    const keys_before = try account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(keys_before);

    const pickled = try account.pickle(std.testing.allocator, pickle_key);
    defer std.testing.allocator.free(pickled);

    // Unpickle into a new account
    const restored = try OlmAccount.fromPickle(std.testing.allocator, pickled, pickle_key);
    defer restored.deinit(std.testing.allocator);

    const keys_after = try restored.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(keys_after);

    // Identity keys should be identical after round-trip
    try std.testing.expectEqualStrings(keys_before, keys_after);
}

test "OlmSession: pickle/fromPickle round-trip" {
    const pickle_key = "test_pickling_key_32bytes_long!!";

    // Setup: Create accounts and establish a session
    const alice = try OlmAccount.init(std.testing.allocator);
    defer alice.deinit(std.testing.allocator);
    const bob = try OlmAccount.init(std.testing.allocator);
    defer bob.deinit(std.testing.allocator);

    try bob.generateOneTimeKeys(std.testing.allocator, 1);

    const bob_id_keys_json = try bob.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(bob_id_keys_json);
    const bob_otkeys_json = try bob.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(bob_otkeys_json);

    const bob_id_key = extractCurve25519Key(bob_id_keys_json);
    const bob_ot_key = extractOneTimeKey(bob_otkeys_json);

    // Alice creates outbound session
    const session = try OlmSession.initOutbound(
        std.testing.allocator,
        alice,
        bob_id_key,
        bob_ot_key,
    );
    defer session.deinit(std.testing.allocator);

    // Pickle and unpickle the session
    const pickled = try session.pickle(std.testing.allocator, pickle_key);
    defer std.testing.allocator.free(pickled);

    const restored_session = try OlmSession.fromPickle(std.testing.allocator, pickled, pickle_key);
    defer restored_session.deinit(std.testing.allocator);

    // Test: Restored session can encrypt messages
    const plaintext = "hello from pickled session";
    const ciphertext = try restored_session.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext.body);

    // Bob creates inbound session and decrypts
    const inbound = try OlmSession.initInbound(
        std.testing.allocator,
        bob,
        ciphertext,
    );
    defer inbound.deinit(std.testing.allocator);

    const decrypted = try inbound.decrypt(std.testing.allocator, ciphertext);
    defer std.testing.allocator.free(decrypted);
    try std.testing.expectEqualStrings(plaintext, decrypted);
}
