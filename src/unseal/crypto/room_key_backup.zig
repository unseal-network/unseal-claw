const std = @import("std");
const builtin = @import("builtin");

const AES_BLOCK: usize = 16;
const BACKUP_HKDF_LEN: usize = 80;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const X25519 = std.crypto.dh.X25519;

pub const RAW_BACKUP_PRIVATE_KEY_FORMAT = "raw-base64-no-pad-32-byte-backup-private-key";

threadlocal var test_ephemeral_seed: ?[32]u8 = null;

const BackupHkdfSaltMode = enum {
    libolm_compat,
    spec_zero32,
};

pub const RoomKeyBackupError = error{
    UnsupportedBackupAlgorithm,
    MissingBackupVersion,
    MissingBackupPublicKey,
    BackupCryptoNotImplemented,
    InvalidBackupBase64,
    InvalidBackupCiphertext,
    InvalidBackupMac,
    InvalidBackupPadding,
    InvalidBackupPayload,
    InvalidBackupPrivateKey,
    InvalidBackupPublicKey,
};

fn setTestEphemeralSeedForBackup(seed: ?[32]u8) void {
    if (!builtin.is_test) return;
    test_ephemeral_seed = seed;
}

pub const BackupVersion = struct {
    version: []u8,
    public_key: []u8,
    trusted: bool,

    pub fn deinit(self: BackupVersion, allocator: std.mem.Allocator) void {
        allocator.free(self.version);
        allocator.free(self.public_key);
    }
};

pub const CreatedBackup = struct {
    private_key: [32]u8,
    public_key: []u8,
    auth_data_json: []u8,
    /// Raw 32-byte Matrix backup private key encoded as standard base64 without padding.
    /// This is intentionally not a standard Matrix recovery key.
    recovery_key: []u8,

    pub fn deinit(self: *CreatedBackup, allocator: std.mem.Allocator) void {
        @memset(self.private_key[0..], 0);
        allocator.free(self.public_key);
        allocator.free(self.auth_data_json);
        @memset(self.recovery_key, 0);
        allocator.free(self.recovery_key);
    }
};

pub const BackupSessionInput = struct {
    backup_public_key: []const u8,
    room_id: []const u8,
    session_id: []const u8,
    session_key: []const u8,
    sender_key: []const u8,
    sender_signing_key: []const u8,
    first_message_index: u32,
    is_verified: bool,
    forwarded_count: u32,
};

pub const RestoredBackupSession = struct {
    room_id: []u8,
    session_id: []u8,
    session_key: []u8,
    sender_key: []u8,
    sender_signing_key: []u8,
    first_message_index: u32,
    forwarded_count: u32,
    is_verified: bool,

    pub fn deinit(self: RestoredBackupSession, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.session_id);
        allocator.free(self.session_key);
        allocator.free(self.sender_key);
        allocator.free(self.sender_signing_key);
    }
};

pub const ParsedRoomKeyBackupKeys = struct {
    sessions: []RestoredBackupSession,
    total_sessions: u32,
    skipped_sessions: u32,

    pub fn deinit(self: ParsedRoomKeyBackupKeys, allocator: std.mem.Allocator) void {
        for (self.sessions) |session| session.deinit(allocator);
        allocator.free(self.sessions);
    }
};

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn getObjectField(map: std.json.ObjectMap, key: []const u8) !std.json.ObjectMap {
    const value = map.get(key) orelse return RoomKeyBackupError.InvalidBackupPayload;
    return switch (value) {
        .object => |obj| obj,
        else => RoomKeyBackupError.InvalidBackupPayload,
    };
}

fn requiredStringField(map: std.json.ObjectMap, key: []const u8) ![]const u8 {
    return getStringField(map, key) orelse RoomKeyBackupError.InvalidBackupPayload;
}

fn requiredBoolField(map: std.json.ObjectMap, key: []const u8) !bool {
    const value = map.get(key) orelse return RoomKeyBackupError.InvalidBackupPayload;
    return switch (value) {
        .bool => |b| b,
        else => RoomKeyBackupError.InvalidBackupPayload,
    };
}

fn requiredU32Field(map: std.json.ObjectMap, key: []const u8) !u32 {
    const value = map.get(key) orelse return RoomKeyBackupError.InvalidBackupPayload;
    const integer = switch (value) {
        .integer => |i| i,
        else => return RoomKeyBackupError.InvalidBackupPayload,
    };
    if (integer < 0 or integer > std.math.maxInt(u32)) return RoomKeyBackupError.InvalidBackupPayload;
    return @intCast(integer);
}

pub fn parseBackupVersion(allocator: std.mem.Allocator, json: []const u8, trusted: bool) !BackupVersion {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return RoomKeyBackupError.MissingBackupVersion,
    };

    const version_raw = getStringField(root, "version") orelse return RoomKeyBackupError.MissingBackupVersion;
    const auth_data_value = root.get("auth_data") orelse return RoomKeyBackupError.MissingBackupPublicKey;
    const auth_data = switch (auth_data_value) {
        .object => |obj| obj,
        else => return RoomKeyBackupError.MissingBackupPublicKey,
    };

    const algorithm = getStringField(root, "algorithm") orelse return RoomKeyBackupError.UnsupportedBackupAlgorithm;
    if (!std.mem.eql(u8, algorithm, "m.megolm_backup.v1.curve25519-aes-sha2")) {
        return RoomKeyBackupError.UnsupportedBackupAlgorithm;
    }

    const public_key_raw = getStringField(auth_data, "public_key") orelse return RoomKeyBackupError.MissingBackupPublicKey;

    const version = try allocator.dupe(u8, version_raw);
    errdefer allocator.free(version);
    const public_key = try allocator.dupe(u8, public_key_raw);
    errdefer allocator.free(public_key);

    return .{
        .version = version,
        .public_key = public_key,
        .trusted = trusted,
    };
}

fn buildPlainSessionDataJson(allocator: std.mem.Allocator, input: BackupSessionInput) ![]u8 {
    const SenderClaimedKeys = struct {
        ed25519: []const u8,
    };
    const PlainSessionData = struct {
        algorithm: []const u8,
        forwarding_curve25519_key_chain: []const []const u8,
        sender_claimed_keys: SenderClaimedKeys,
        sender_key: []const u8,
        session_key: []const u8,
    };

    return std.json.Stringify.valueAlloc(allocator, PlainSessionData{
        .algorithm = "m.megolm.v1.aes-sha2",
        .forwarding_curve25519_key_chain = &.{},
        .sender_claimed_keys = .{ .ed25519 = input.sender_signing_key },
        .sender_key = input.sender_key,
        .session_key = input.session_key,
    }, .{});
}

fn pkcs7Pad(allocator: std.mem.Allocator, plain: []const u8, block_size: u8) ![]u8 {
    if (block_size == 0) return RoomKeyBackupError.InvalidBackupPadding;

    const rem = plain.len % block_size;
    const pad_len: u8 = @intCast(if (rem == 0) block_size else block_size - rem);
    const out = try allocator.alloc(u8, plain.len + pad_len);
    @memcpy(out[0..plain.len], plain);
    @memset(out[plain.len..], pad_len);
    return out;
}

fn pkcs7Unpad(data: []const u8, block_size: u8) ![]const u8 {
    if (data.len == 0 or data.len % AES_BLOCK != 0) return RoomKeyBackupError.InvalidBackupPadding;

    const pad_len = data[data.len - 1];
    if (pad_len == 0 or pad_len > block_size or pad_len > data.len) {
        return RoomKeyBackupError.InvalidBackupPadding;
    }

    for (data[data.len - pad_len ..]) |byte| {
        if (byte != pad_len) return RoomKeyBackupError.InvalidBackupPadding;
    }

    return data[0 .. data.len - pad_len];
}

fn hkdfSha25680(shared_secret: [32]u8, salt_mode: BackupHkdfSaltMode) [BACKUP_HKDF_LEN]u8 {
    const libolm_salt = [_]u8{0};
    const spec_salt = [_]u8{0} ** 32;
    const salt: []const u8 = switch (salt_mode) {
        .libolm_compat => libolm_salt[0..],
        .spec_zero32 => spec_salt[0..],
    };

    var prk: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&prk, &shared_secret, salt);

    var out: [BACKUP_HKDF_LEN]u8 = undefined;
    var previous: [HmacSha256.mac_length]u8 = undefined;
    var previous_len: usize = 0;
    var written: usize = 0;
    var counter: u8 = 1;

    while (written < out.len) : (counter += 1) {
        var hmac = HmacSha256.init(&prk);
        hmac.update(previous[0..previous_len]);
        hmac.update("");
        hmac.update(&[_]u8{counter});
        hmac.final(&previous);

        const copy_len = @min(previous.len, out.len - written);
        @memcpy(out[written .. written + copy_len], previous[0..copy_len]);
        written += copy_len;
        previous_len = previous.len;
    }

    return out;
}

fn aesCbcEncrypt(allocator: std.mem.Allocator, key: [32]u8, iv: [16]u8, plain: []const u8) ![]u8 {
    const padded = try pkcs7Pad(allocator, plain, AES_BLOCK);
    defer allocator.free(padded);

    const out = try allocator.alloc(u8, padded.len);
    errdefer allocator.free(out);

    const enc = std.crypto.core.aes.Aes256.initEnc(key);
    var previous = iv;
    var offset: usize = 0;
    while (offset < padded.len) : (offset += AES_BLOCK) {
        var block: [AES_BLOCK]u8 = undefined;
        @memcpy(block[0..], padded[offset .. offset + AES_BLOCK]);
        for (&block, 0..) |*byte, i| {
            byte.* ^= previous[i];
        }

        var encrypted_block: [AES_BLOCK]u8 = undefined;
        enc.encrypt(&encrypted_block, &block);
        @memcpy(out[offset .. offset + AES_BLOCK], &encrypted_block);
        previous = encrypted_block;
    }

    return out;
}

fn aesCbcDecrypt(allocator: std.mem.Allocator, key: [32]u8, iv: [16]u8, ciphertext: []const u8) ![]u8 {
    if (ciphertext.len == 0 or ciphertext.len % AES_BLOCK != 0) {
        return RoomKeyBackupError.InvalidBackupCiphertext;
    }

    const buf = try allocator.dupe(u8, ciphertext);
    defer allocator.free(buf);

    const dec = std.crypto.core.aes.Aes256.initDec(key);
    var previous = iv;
    var offset: usize = 0;
    while (offset < buf.len) : (offset += AES_BLOCK) {
        var ciphertext_block: [AES_BLOCK]u8 = undefined;
        @memcpy(ciphertext_block[0..], buf[offset .. offset + AES_BLOCK]);

        var plain_block: [AES_BLOCK]u8 = undefined;
        dec.decrypt(&plain_block, &ciphertext_block);
        for (&plain_block, 0..) |*byte, i| {
            byte.* ^= previous[i];
        }

        @memcpy(buf[offset .. offset + AES_BLOCK], &plain_block);
        previous = ciphertext_block;
    }

    const plain = try pkcs7Unpad(buf, AES_BLOCK);
    return allocator.dupe(u8, plain);
}

fn base64NoPadEncode(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard_no_pad.Encoder;
    const out = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    _ = encoder.encode(out, bytes);
    return out;
}

fn base64NoPadDecodeAlloc(allocator: std.mem.Allocator, encoded: []const u8) ![]u8 {
    const decoder = std.base64.standard_no_pad.Decoder;
    const decoded_len = decoder.calcSizeForSlice(encoded) catch return RoomKeyBackupError.InvalidBackupBase64;
    const out = try allocator.alloc(u8, decoded_len);
    errdefer allocator.free(out);
    decoder.decode(out, encoded) catch return RoomKeyBackupError.InvalidBackupBase64;
    return out;
}

fn base64NoPadDecodeFixed(comptime len: usize, encoded: []const u8) ![len]u8 {
    const decoder = std.base64.standard_no_pad.Decoder;
    const decoded_len = decoder.calcSizeForSlice(encoded) catch return RoomKeyBackupError.InvalidBackupBase64;
    if (decoded_len != len) return RoomKeyBackupError.InvalidBackupBase64;

    var out: [len]u8 = undefined;
    decoder.decode(&out, encoded) catch return RoomKeyBackupError.InvalidBackupBase64;
    return out;
}

pub fn deriveBackupPublicKeyBase64(allocator: std.mem.Allocator, private_key: [32]u8) ![]u8 {
    const public_key = X25519.recoverPublicKey(private_key) catch return RoomKeyBackupError.InvalidBackupPrivateKey;
    return base64NoPadEncode(allocator, &public_key);
}

pub fn createRoomKeyBackup(allocator: std.mem.Allocator) !CreatedBackup {
    var key_pair = X25519.KeyPair.generate();
    errdefer @memset(key_pair.secret_key[0..], 0);

    const public_key = try base64NoPadEncode(allocator, &key_pair.public_key);
    errdefer allocator.free(public_key);

    const auth_data_json = try std.json.Stringify.valueAlloc(allocator, struct {
        public_key: []const u8,
    }{
        .public_key = public_key,
    }, .{});
    errdefer allocator.free(auth_data_json);

    const recovery_key = try base64NoPadEncode(allocator, &key_pair.secret_key);
    errdefer {
        @memset(recovery_key, 0);
        allocator.free(recovery_key);
    }

    return .{
        .private_key = key_pair.secret_key,
        .public_key = public_key,
        .auth_data_json = auth_data_json,
        .recovery_key = recovery_key,
    };
}

fn makeEphemeralKeyPair() !X25519.KeyPair {
    if (builtin.is_test) {
        if (test_ephemeral_seed) |seed| {
            return X25519.KeyPair.generateDeterministic(seed) catch return RoomKeyBackupError.InvalidBackupPrivateKey;
        }
    }

    return X25519.KeyPair.generate();
}

fn deriveBackupKeys(secret_key: [32]u8, public_key: [32]u8) !struct {
    aes_key: [32]u8,
    hmac_key: [32]u8,
    iv: [16]u8,
} {
    return deriveBackupKeysWithSaltMode(secret_key, public_key, .libolm_compat);
}

fn deriveBackupKeysWithSaltMode(secret_key: [32]u8, public_key: [32]u8, salt_mode: BackupHkdfSaltMode) !struct {
    aes_key: [32]u8,
    hmac_key: [32]u8,
    iv: [16]u8,
} {
    const shared_secret = X25519.scalarmult(secret_key, public_key) catch return RoomKeyBackupError.InvalidBackupPublicKey;
    const key_material = hkdfSha25680(shared_secret, salt_mode);
    return .{
        .aes_key = key_material[0..32].*,
        .hmac_key = key_material[32..64].*,
        .iv = key_material[64..80].*,
    };
}

fn computeTruncatedMac(hmac_key: [32]u8, ciphertext: []const u8) [8]u8 {
    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, ciphertext, &hmac_key);
    return mac[0..8].*;
}

fn computeLibolmCompatMac(hmac_key: [32]u8) [8]u8 {
    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, "", &hmac_key);
    return mac[0..8].*;
}

pub fn buildKeyBackupDataJson(allocator: std.mem.Allocator, input: BackupSessionInput) ![]u8 {
    return buildKeyBackupDataJsonWithSaltMode(allocator, input, .libolm_compat);
}

fn buildKeyBackupDataJsonWithSaltMode(allocator: std.mem.Allocator, input: BackupSessionInput, salt_mode: BackupHkdfSaltMode) ![]u8 {
    const backup_public_key = base64NoPadDecodeFixed(32, input.backup_public_key) catch return RoomKeyBackupError.InvalidBackupPublicKey;
    const ephemeral = try makeEphemeralKeyPair();
    const keys = try deriveBackupKeysWithSaltMode(ephemeral.secret_key, backup_public_key, salt_mode);

    const plain_session_data = try buildPlainSessionDataJson(allocator, input);
    defer allocator.free(plain_session_data);

    const ciphertext = try aesCbcEncrypt(allocator, keys.aes_key, keys.iv, plain_session_data);
    defer allocator.free(ciphertext);

    const ephemeral_b64 = try base64NoPadEncode(allocator, &ephemeral.public_key);
    defer allocator.free(ephemeral_b64);

    const ciphertext_b64 = try base64NoPadEncode(allocator, ciphertext);
    defer allocator.free(ciphertext_b64);

    const mac = switch (salt_mode) {
        .libolm_compat => computeLibolmCompatMac(keys.hmac_key),
        .spec_zero32 => computeTruncatedMac(keys.hmac_key, ciphertext),
    };
    const mac_b64 = try base64NoPadEncode(allocator, &mac);
    defer allocator.free(mac_b64);

    const Payload = struct {
        first_message_index: u32,
        forwarded_count: u32,
        is_verified: bool,
        session_data: struct {
            ephemeral: []const u8,
            ciphertext: []const u8,
            mac: []const u8,
        },
    };

    return std.json.Stringify.valueAlloc(allocator, Payload{
        .first_message_index = input.first_message_index,
        .forwarded_count = input.forwarded_count,
        .is_verified = input.is_verified,
        .session_data = .{
            .ephemeral = ephemeral_b64,
            .ciphertext = ciphertext_b64,
            .mac = mac_b64,
        },
    }, .{});
}

pub fn decryptKeyBackupDataJson(
    allocator: std.mem.Allocator,
    private_key: [32]u8,
    payload_json: []const u8,
) !RestoredBackupSession {
    return decryptKeyBackupDataJsonWithIds(allocator, private_key, "", "", payload_json);
}

fn decryptKeyBackupDataJsonWithIds(
    allocator: std.mem.Allocator,
    private_key: [32]u8,
    room_id_raw: []const u8,
    session_id_raw: []const u8,
    payload_json: []const u8,
) !RestoredBackupSession {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload_json, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return RoomKeyBackupError.InvalidBackupPayload,
    };
    const first_message_index = try requiredU32Field(root, "first_message_index");
    const forwarded_count = try requiredU32Field(root, "forwarded_count");
    const is_verified = try requiredBoolField(root, "is_verified");
    const session_data = try getObjectField(root, "session_data");
    const ephemeral_b64 = try requiredStringField(session_data, "ephemeral");
    const ciphertext_b64 = try requiredStringField(session_data, "ciphertext");
    const mac_b64 = try requiredStringField(session_data, "mac");

    const ephemeral_public_key = base64NoPadDecodeFixed(32, ephemeral_b64) catch return RoomKeyBackupError.InvalidBackupPayload;
    const ciphertext = try base64NoPadDecodeAlloc(allocator, ciphertext_b64);
    defer allocator.free(ciphertext);
    const stored_mac = base64NoPadDecodeFixed(8, mac_b64) catch return RoomKeyBackupError.InvalidBackupMac;

    var keys = try deriveBackupKeysWithSaltMode(private_key, ephemeral_public_key, .libolm_compat);
    const computed_mac = computeLibolmCompatMac(keys.hmac_key);
    if (!std.crypto.timing_safe.eql([8]u8, computed_mac, stored_mac)) {
        const spec_keys = try deriveBackupKeysWithSaltMode(private_key, ephemeral_public_key, .spec_zero32);
        const spec_mac = computeTruncatedMac(spec_keys.hmac_key, ciphertext);
        if (!std.crypto.timing_safe.eql([8]u8, spec_mac, stored_mac)) {
            return RoomKeyBackupError.InvalidBackupMac;
        }
        keys = spec_keys;
    }

    const plain_session_data = try aesCbcDecrypt(allocator, keys.aes_key, keys.iv, ciphertext);
    defer allocator.free(plain_session_data);

    const plain_parsed = std.json.parseFromSlice(std.json.Value, allocator, plain_session_data, .{}) catch
        return RoomKeyBackupError.InvalidBackupPayload;
    defer plain_parsed.deinit();

    const plain_root = switch (plain_parsed.value) {
        .object => |obj| obj,
        else => return RoomKeyBackupError.InvalidBackupPayload,
    };
    const session_key_raw = try requiredStringField(plain_root, "session_key");
    const sender_key_raw = try requiredStringField(plain_root, "sender_key");
    const sender_claimed_keys = try getObjectField(plain_root, "sender_claimed_keys");
    const sender_signing_key_raw = try requiredStringField(sender_claimed_keys, "ed25519");

    const room_id = try allocator.dupe(u8, room_id_raw);
    errdefer allocator.free(room_id);
    const session_id = try allocator.dupe(u8, session_id_raw);
    errdefer allocator.free(session_id);
    const session_key = try allocator.dupe(u8, session_key_raw);
    errdefer allocator.free(session_key);
    const sender_key = try allocator.dupe(u8, sender_key_raw);
    errdefer allocator.free(sender_key);
    const sender_signing_key = try allocator.dupe(u8, sender_signing_key_raw);
    errdefer allocator.free(sender_signing_key);

    return .{
        .room_id = room_id,
        .session_id = session_id,
        .session_key = session_key,
        .sender_key = sender_key,
        .sender_signing_key = sender_signing_key,
        .first_message_index = first_message_index,
        .forwarded_count = forwarded_count,
        .is_verified = is_verified,
    };
}

pub fn parseRoomKeyBackupKeysJson(
    allocator: std.mem.Allocator,
    private_key: [32]u8,
    response_json: []const u8,
) ![]RestoredBackupSession {
    var parsed = try parseRoomKeyBackupKeysJsonBestEffort(allocator, private_key, response_json);
    errdefer parsed.deinit(allocator);
    if (parsed.skipped_sessions != 0) return RoomKeyBackupError.InvalidBackupMac;
    return parsed.sessions;
}

pub fn parseRoomKeyBackupKeysJsonBestEffort(
    allocator: std.mem.Allocator,
    private_key: [32]u8,
    response_json: []const u8,
) !ParsedRoomKeyBackupKeys {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, response_json, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return RoomKeyBackupError.InvalidBackupPayload,
    };
    const rooms = try getObjectField(root, "rooms");

    var restored_sessions: std.ArrayListUnmanaged(RestoredBackupSession) = .empty;
    errdefer {
        for (restored_sessions.items) |session| session.deinit(allocator);
        restored_sessions.deinit(allocator);
    }
    var total_sessions: u32 = 0;
    var skipped_sessions: u32 = 0;

    var room_it = rooms.iterator();
    while (room_it.next()) |room_entry| {
        const room_obj = switch (room_entry.value_ptr.*) {
            .object => |obj| obj,
            else => return RoomKeyBackupError.InvalidBackupPayload,
        };
        const sessions = try getObjectField(room_obj, "sessions");

        var session_it = sessions.iterator();
        while (session_it.next()) |session_entry| {
            total_sessions += 1;
            const session_value = switch (session_entry.value_ptr.*) {
                .object => session_entry.value_ptr.*,
                else => {
                    skipped_sessions += 1;
                    continue;
                },
            };
            const payload_json = try std.json.Stringify.valueAlloc(allocator, session_value, .{});
            defer allocator.free(payload_json);

            try restored_sessions.ensureUnusedCapacity(allocator, 1);
            const restored = decryptKeyBackupDataJsonWithIds(
                allocator,
                private_key,
                room_entry.key_ptr.*,
                session_entry.key_ptr.*,
                payload_json,
            ) catch |err| switch (err) {
                RoomKeyBackupError.InvalidBackupBase64,
                RoomKeyBackupError.InvalidBackupCiphertext,
                RoomKeyBackupError.InvalidBackupMac,
                RoomKeyBackupError.InvalidBackupPadding,
                RoomKeyBackupError.InvalidBackupPayload,
                => {
                    skipped_sessions += 1;
                    continue;
                },
                else => return err,
            };
            restored_sessions.appendAssumeCapacity(restored);
        }
    }

    return .{
        .sessions = try restored_sessions.toOwnedSlice(allocator),
        .total_sessions = total_sessions,
        .skipped_sessions = skipped_sessions,
    };
}

test "RoomKeyBackup parses supported backup version" {
    const allocator = std.testing.allocator;
    const json =
        \\{
        \\  "version": "7",
        \\  "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
        \\  "auth_data": {
        \\    "public_key": "test-public-key"
        \\  }
        \\}
    ;

    const backup = try parseBackupVersion(allocator, json, true);
    defer backup.deinit(allocator);

    try std.testing.expectEqualStrings("7", backup.version);
    try std.testing.expectEqualStrings("test-public-key", backup.public_key);
    try std.testing.expect(backup.trusted);
}

test "RoomKeyBackup creates backup auth data and raw private key recovery material" {
    const allocator = std.testing.allocator;
    var created = try createRoomKeyBackup(allocator);
    errdefer created.deinit(allocator);

    const derived_public_key = try deriveBackupPublicKeyBase64(allocator, created.private_key);
    defer allocator.free(derived_public_key);

    try std.testing.expectEqualStrings(derived_public_key, created.public_key);
    try std.testing.expectEqual(@as(usize, 43), created.recovery_key.len);

    const decoder = std.base64.standard_no_pad.Decoder;
    const decoded_len = try decoder.calcSizeForSlice(created.recovery_key);
    try std.testing.expectEqual(@as(usize, 32), decoded_len);
    var decoded_private_key: [32]u8 = undefined;
    decoder.decode(&decoded_private_key, created.recovery_key) catch return error.InvalidRecoveryKey;
    defer @memset(decoded_private_key[0..], 0);
    try std.testing.expectEqualSlices(u8, &created.private_key, &decoded_private_key);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, created.auth_data_json, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings(created.public_key, root.get("public_key").?.string);

    created.deinit(allocator);
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 32), &created.private_key);
}

test "RoomKeyBackup rejects unsupported backup algorithm" {
    const allocator = std.testing.allocator;
    const json =
        \\{
        \\  "version": "7",
        \\  "algorithm": "m.megolm_backup.v1.invalid",
        \\  "auth_data": {
        \\    "public_key": "test-public-key"
        \\  }
        \\}
    ;

    try std.testing.expectError(RoomKeyBackupError.UnsupportedBackupAlgorithm, parseBackupVersion(allocator, json, false));
}

fn buildTestBackupInput(backup_public_key: []const u8) BackupSessionInput {
    return .{
        .backup_public_key = backup_public_key,
        .room_id = "!room:example.com",
        .session_id = "session-id",
        .session_key = "SESSION_SECRET",
        .sender_key = "curve-sender",
        .sender_signing_key = "sign-sender",
        .first_message_index = 7,
        .is_verified = true,
        .forwarded_count = 3,
    };
}

const TamperField = enum {
    ciphertext,
    mac,
};

fn flipBase64Char(bytes: []u8) void {
    bytes[0] = if (bytes[0] == 'A') 'B' else 'A';
}

fn tamperSessionDataField(
    allocator: std.mem.Allocator,
    payload_json: []const u8,
    field: TamperField,
) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload_json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const session_data = root.get("session_data").?.object;
    const ephemeral = session_data.get("ephemeral").?.string;
    const ciphertext = session_data.get("ciphertext").?.string;
    const mac = session_data.get("mac").?.string;

    const tampered_ciphertext = try allocator.dupe(u8, ciphertext);
    defer allocator.free(tampered_ciphertext);
    const tampered_mac = try allocator.dupe(u8, mac);
    defer allocator.free(tampered_mac);

    switch (field) {
        .ciphertext => flipBase64Char(tampered_ciphertext),
        .mac => flipBase64Char(tampered_mac),
    }

    const Payload = struct {
        first_message_index: i64,
        forwarded_count: i64,
        is_verified: bool,
        session_data: struct {
            ephemeral: []const u8,
            ciphertext: []const u8,
            mac: []const u8,
        },
    };

    return std.json.Stringify.valueAlloc(allocator, Payload{
        .first_message_index = root.get("first_message_index").?.integer,
        .forwarded_count = root.get("forwarded_count").?.integer,
        .is_verified = root.get("is_verified").?.bool,
        .session_data = .{
            .ephemeral = ephemeral,
            .ciphertext = tampered_ciphertext,
            .mac = tampered_mac,
        },
    }, .{});
}

test "RoomKeyBackup upload payload encrypts session data" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{1} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(payload);

    try std.testing.expect(std.mem.indexOf(u8, payload, "SESSION_SECRET") == null);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try std.testing.expectEqual(@as(i64, 7), root.get("first_message_index").?.integer);
    try std.testing.expectEqual(@as(i64, 3), root.get("forwarded_count").?.integer);
    try std.testing.expect(root.get("is_verified").?.bool);

    const session_data = root.get("session_data").?.object;
    try std.testing.expect(session_data.get("ephemeral").?.string.len > 0);
    try std.testing.expect(session_data.get("ciphertext").?.string.len > 0);
    try std.testing.expect(session_data.get("mac").?.string.len > 0);
}

test "RoomKeyBackup decrypts uploaded session data roundtrip" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{2} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(payload);

    const restored = try decryptKeyBackupDataJson(allocator, private_key, payload);
    defer restored.deinit(allocator);

    try std.testing.expectEqualStrings("SESSION_SECRET", restored.session_key);
    try std.testing.expectEqualStrings("curve-sender", restored.sender_key);
}

test "RoomKeyBackup decrypt accepts legacy spec zero salt payload" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{7} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJsonWithSaltMode(allocator, buildTestBackupInput(public_key), .spec_zero32);
    defer allocator.free(payload);

    const restored = try decryptKeyBackupDataJson(allocator, private_key, payload);
    defer restored.deinit(allocator);

    try std.testing.expectEqualStrings("SESSION_SECRET", restored.session_key);
    try std.testing.expectEqualStrings("curve-sender", restored.sender_key);
}

test "RoomKeyBackup parses full backup keys response" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{7} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(payload);

    const response_json = try std.fmt.allocPrint(
        allocator,
        "{{\"rooms\":{{\"!room:example.com\":{{\"sessions\":{{\"session-id\":{s}}}}}}}}}",
        .{payload},
    );
    defer allocator.free(response_json);

    const restored = try parseRoomKeyBackupKeysJson(allocator, private_key, response_json);
    defer {
        for (restored) |session| session.deinit(allocator);
        allocator.free(restored);
    }

    try std.testing.expectEqual(@as(usize, 1), restored.len);
    try std.testing.expectEqualStrings("!room:example.com", restored[0].room_id);
    try std.testing.expectEqualStrings("session-id", restored[0].session_id);
    try std.testing.expectEqualStrings("SESSION_SECRET", restored[0].session_key);
    try std.testing.expectEqualStrings("curve-sender", restored[0].sender_key);
    try std.testing.expectEqualStrings("sign-sender", restored[0].sender_signing_key);
    try std.testing.expectEqual(@as(u32, 7), restored[0].first_message_index);
    try std.testing.expectEqual(@as(u32, 3), restored[0].forwarded_count);
    try std.testing.expect(restored[0].is_verified);
}

test "RoomKeyBackup best-effort parse skips corrupt session entries" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const wrong_private_key = [_]u8{8} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);
    const wrong_public_key = try deriveBackupPublicKeyBase64(allocator, wrong_private_key);
    defer allocator.free(wrong_public_key);

    setTestEphemeralSeedForBackup([_]u8{7} ** 32);
    const valid_payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(valid_payload);
    const corrupt_payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(wrong_public_key));
    defer allocator.free(corrupt_payload);
    setTestEphemeralSeedForBackup(null);

    const response_json = try std.fmt.allocPrint(
        allocator,
        "{{\"rooms\":{{\"!room:example.com\":{{\"sessions\":{{\"valid-session\":{s},\"corrupt-session\":{s}}}}}}}}}",
        .{ valid_payload, corrupt_payload },
    );
    defer allocator.free(response_json);

    var parsed = try parseRoomKeyBackupKeysJsonBestEffort(allocator, private_key, response_json);
    defer parsed.deinit(allocator);

    try std.testing.expectEqual(@as(u32, 2), parsed.total_sessions);
    try std.testing.expectEqual(@as(u32, 1), parsed.skipped_sessions);
    try std.testing.expectEqual(@as(usize, 1), parsed.sessions.len);
    try std.testing.expectEqualStrings("valid-session", parsed.sessions[0].session_id);

    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupMac,
        parseRoomKeyBackupKeysJson(allocator, private_key, response_json),
    );
}

test "RoomKeyBackup decrypt rejects wrong backup private key" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const wrong_private_key = [_]u8{8} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{3} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(payload);

    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupMac,
        decryptKeyBackupDataJson(allocator, wrong_private_key, payload),
    );
}

test "RoomKeyBackup decrypt rejects tampered ciphertext and mac" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;
    const public_key = try deriveBackupPublicKeyBase64(allocator, private_key);
    defer allocator.free(public_key);

    setTestEphemeralSeedForBackup([_]u8{4} ** 32);
    defer setTestEphemeralSeedForBackup(null);

    const payload = try buildKeyBackupDataJson(allocator, buildTestBackupInput(public_key));
    defer allocator.free(payload);

    const tampered_ciphertext = try tamperSessionDataField(allocator, payload, .ciphertext);
    defer allocator.free(tampered_ciphertext);
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, tampered_ciphertext),
    );

    const tampered_mac = try tamperSessionDataField(allocator, payload, .mac);
    defer allocator.free(tampered_mac);
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupMac,
        decryptKeyBackupDataJson(allocator, private_key, tampered_mac),
    );
}

test "RoomKeyBackup decrypt rejects malformed and invalid payload shapes" {
    const allocator = std.testing.allocator;
    const private_key = [_]u8{9} ** 32;

    try std.testing.expectError(
        error.SyntaxError,
        decryptKeyBackupDataJson(allocator, private_key, "not-json"),
    );
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, "[]"),
    );
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, "{}"),
    );
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, "{\"session_data\":42}"),
    );
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, "{\"session_data\":{\"ephemeral\":42,\"ciphertext\":\"AA\",\"mac\":\"AA\"}}"),
    );
    try std.testing.expectError(
        RoomKeyBackupError.InvalidBackupPayload,
        decryptKeyBackupDataJson(allocator, private_key, "{\"session_data\":{\"ephemeral\":\"AA\",\"ciphertext\":\"AA\"}}"),
    );
}

test "RoomKeyBackup pkcs7 padding handles empty and block boundary input" {
    const allocator = std.testing.allocator;

    const empty_padded = try pkcs7Pad(allocator, "", AES_BLOCK);
    defer allocator.free(empty_padded);
    try std.testing.expectEqual(@as(usize, AES_BLOCK), empty_padded.len);
    for (empty_padded) |byte| {
        try std.testing.expectEqual(@as(u8, AES_BLOCK), byte);
    }

    const boundary_padded = try pkcs7Pad(allocator, "1234567890123456", AES_BLOCK);
    defer allocator.free(boundary_padded);
    try std.testing.expectEqual(@as(usize, AES_BLOCK * 2), boundary_padded.len);
    try std.testing.expectEqualStrings("1234567890123456", boundary_padded[0..AES_BLOCK]);
    for (boundary_padded[AES_BLOCK..]) |byte| {
        try std.testing.expectEqual(@as(u8, AES_BLOCK), byte);
    }
}

test "RoomKeyBackup pkcs7 unpad rejects invalid padding" {
    var invalid_zero = [_]u8{0} ** AES_BLOCK;
    try std.testing.expectError(RoomKeyBackupError.InvalidBackupPadding, pkcs7Unpad(&invalid_zero, AES_BLOCK));

    var invalid_value = [_]u8{1} ** AES_BLOCK;
    invalid_value[AES_BLOCK - 1] = AES_BLOCK + 1;
    try std.testing.expectError(RoomKeyBackupError.InvalidBackupPadding, pkcs7Unpad(&invalid_value, AES_BLOCK));

    var invalid_mismatch = [_]u8{1} ** AES_BLOCK;
    invalid_mismatch[AES_BLOCK - 1] = 2;
    try std.testing.expectError(RoomKeyBackupError.InvalidBackupPadding, pkcs7Unpad(&invalid_mismatch, AES_BLOCK));
}
