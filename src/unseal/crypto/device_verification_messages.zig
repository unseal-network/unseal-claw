const std = @import("std");

const SAS_EMOJI = [64][]const u8{
    "\xf0\x9f\x90\xb6", // 🐶
    "\xf0\x9f\x90\xb1", // 🐱
    "\xf0\x9f\xa6\x81", // 🦁
    "\xf0\x9f\x90\x8e", // 🐎
    "\xf0\x9f\xa6\x84", // 🦄
    "\xf0\x9f\x90\xb7", // 🐷
    "\xf0\x9f\x90\x98", // 🐘
    "\xf0\x9f\x90\xb0", // 🐰
    "\xf0\x9f\x90\xbc", // 🐼
    "\xf0\x9f\x90\x93", // 🐓
    "\xf0\x9f\x90\xa7", // 🐧
    "\xf0\x9f\x90\xa2", // 🐢
    "\xf0\x9f\x90\x9f", // 🐟
    "\xf0\x9f\x90\x99", // 🐙
    "\xf0\x9f\xa6\x8b", // 🦋
    "\xf0\x9f\x8c\xb7", // 🌷
    "\xf0\x9f\x8c\xb3", // 🌳
    "\xf0\x9f\x8c\xb5", // 🌵
    "\xf0\x9f\x8d\x84", // 🍄
    "\xf0\x9f\x8c\x8f", // 🌏
    "\xf0\x9f\x8c\x99", // 🌙
    "\xe2\x98\x81\xef\xb8\x8f", // ☁️
    "\xf0\x9f\x94\xa5", // 🔥
    "\xf0\x9f\x8d\x8c", // 🍌
    "\xf0\x9f\x8d\x8e", // 🍎
    "\xf0\x9f\x8d\x93", // 🍓
    "\xf0\x9f\x8c\xbd", // 🌽
    "\xf0\x9f\x8d\x95", // 🍕
    "\xf0\x9f\x8e\x82", // 🎂
    "\xe2\x9d\xa4\xef\xb8\x8f", // ❤️
    "\xf0\x9f\x99\x82", // 🙂
    "\xf0\x9f\xa4\x96", // 🤖
    "\xf0\x9f\x8e\xa9", // 🎩
    "\xf0\x9f\x91\x93", // 👓
    "\xf0\x9f\x94\xa7", // 🔧
    "\xf0\x9f\x8e\x85", // 🎅
    "\xf0\x9f\x91\x8d", // 👍
    "\xe2\x98\x82\xef\xb8\x8f", // ☂️
    "\xe2\x8c\x9b", // ⌛
    "\xe2\x8f\xb0", // ⏰
    "\xf0\x9f\x8e\x81", // 🎁
    "\xf0\x9f\x92\xa1", // 💡
    "\xf0\x9f\x93\x95", // 📕
    "\xe2\x9c\x8f\xef\xb8\x8f", // ✏️
    "\xf0\x9f\x93\x8e", // 📎
    "\xe2\x9c\x82\xef\xb8\x8f", // ✂️
    "\xf0\x9f\x94\x92", // 🔒
    "\xf0\x9f\x94\x91", // 🔑
    "\xf0\x9f\x94\xa8", // 🔨
    "\xe2\x98\x8e\xef\xb8\x8f", // ☎️
    "\xf0\x9f\x8f\x81", // 🏁
    "\xf0\x9f\x9a\x82", // 🚂
    "\xf0\x9f\x9a\xb2", // 🚲
    "\xe2\x9c\x88\xef\xb8\x8f", // ✈️
    "\xf0\x9f\x9a\x80", // 🚀
    "\xf0\x9f\x8f\x86", // 🏆
    "\xe2\x9a\xbd", // ⚽
    "\xf0\x9f\x8e\xb8", // 🎸
    "\xf0\x9f\x8e\xba", // 🎺
    "\xf0\x9f\x94\x94", // 🔔
    "\xe2\x9a\x93", // ⚓
    "\xf0\x9f\x8e\xa7", // 🎧
    "\xf0\x9f\x93\x81", // 📁
    "\xf0\x9f\x93\x8c", // 📌
};

pub const StartArgs = struct {
    from_device: []const u8,
    transaction_id: []const u8,
};

pub const AcceptedParameters = struct {
    hash: []u8,
    key_agreement_protocol: []u8,
    message_authentication_code: []u8,
    short_authentication_string: []u8,

    pub fn deinit(self: *AcceptedParameters, allocator: std.mem.Allocator) void {
        allocator.free(self.hash);
        allocator.free(self.key_agreement_protocol);
        allocator.free(self.message_authentication_code);
        allocator.free(self.short_authentication_string);
    }
};

pub const SasDerivationArgs = struct {
    shared_secret: []const u8,
    initiator_user_id: []const u8,
    initiator_device_id: []const u8,
    initiator_pubkey_b64: []const u8,
    responder_user_id: []const u8,
    responder_device_id: []const u8,
    responder_pubkey_b64: []const u8,
    transaction_id: []const u8,
};

pub const SasInfoArgs = struct {
    initiator_user_id: []const u8,
    initiator_device_id: []const u8,
    initiator_pubkey_b64: []const u8,
    responder_user_id: []const u8,
    responder_device_id: []const u8,
    responder_pubkey_b64: []const u8,
    transaction_id: []const u8,
};

pub const DecimalSas = struct {
    first: u16,
    second: u16,
    third: u16,
};

// Test convenience wrapper for symmetry/regression coverage.
pub const TestSasInput = struct {
    allocator: std.mem.Allocator,
    is_initiator: bool,
    our_user_id: []u8,
    our_device_id: []u8,
    our_pubkey_b64: []u8,
    their_user_id: []u8,
    their_device_id: []u8,
    their_pubkey_b64: []u8,
    transaction_id: []u8,

    pub const InitArgs = struct {
        is_initiator: bool,
        our_user_id: []const u8,
        our_device_id: []const u8,
        our_pubkey_b64: []const u8,
        their_user_id: []const u8,
        their_device_id: []const u8,
        their_pubkey_b64: []const u8,
        transaction_id: []const u8,
    };

    pub fn init(allocator: std.mem.Allocator, args: InitArgs) !TestSasInput {
        const our_user_id = try allocator.dupe(u8, args.our_user_id);
        errdefer allocator.free(our_user_id);

        const our_device_id = try allocator.dupe(u8, args.our_device_id);
        errdefer allocator.free(our_device_id);

        const our_pubkey_b64 = try allocator.dupe(u8, args.our_pubkey_b64);
        errdefer allocator.free(our_pubkey_b64);

        const their_user_id = try allocator.dupe(u8, args.their_user_id);
        errdefer allocator.free(their_user_id);

        const their_device_id = try allocator.dupe(u8, args.their_device_id);
        errdefer allocator.free(their_device_id);

        const their_pubkey_b64 = try allocator.dupe(u8, args.their_pubkey_b64);
        errdefer allocator.free(their_pubkey_b64);

        const transaction_id = try allocator.dupe(u8, args.transaction_id);
        errdefer allocator.free(transaction_id);

        return .{
            .allocator = allocator,
            .is_initiator = args.is_initiator,
            .our_user_id = our_user_id,
            .our_device_id = our_device_id,
            .our_pubkey_b64 = our_pubkey_b64,
            .their_user_id = their_user_id,
            .their_device_id = their_device_id,
            .their_pubkey_b64 = their_pubkey_b64,
            .transaction_id = transaction_id,
        };
    }

    pub fn deinit(self: *TestSasInput) void {
        self.allocator.free(self.our_user_id);
        self.allocator.free(self.our_device_id);
        self.allocator.free(self.our_pubkey_b64);
        self.allocator.free(self.their_user_id);
        self.allocator.free(self.their_device_id);
        self.allocator.free(self.their_pubkey_b64);
        self.allocator.free(self.transaction_id);
        self.* = undefined;
    }
};

pub const NegotiatedParameters = struct {
    hash: []u8,
    key_agreement_protocol: []u8,
    message_authentication_code: []u8,
    short_authentication_string: []u8,

    pub fn deinit(self: *NegotiatedParameters, allocator: std.mem.Allocator) void {
        allocator.free(self.hash);
        allocator.free(self.key_agreement_protocol);
        allocator.free(self.message_authentication_code);
        allocator.free(self.short_authentication_string);
    }
};

pub fn buildCanonicalStartContent(allocator: std.mem.Allocator, args: StartArgs) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"from_device\":\"{s}\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"{s}\"}}",
        .{ args.from_device, args.transaction_id },
    );
}

pub fn calculateCommitment(
    allocator: std.mem.Allocator,
    responder_pubkey_b64: []const u8,
    canonical_start_content: []const u8,
) ![]u8 {
    const commitment_input = try std.fmt.allocPrint(
        allocator,
        "{s}{s}",
        .{ responder_pubkey_b64, canonical_start_content },
    );
    defer allocator.free(commitment_input);

    var hash: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(commitment_input, &hash, .{});

    const encoder = std.base64.standard_no_pad.Encoder;
    const commitment = try allocator.alloc(u8, encoder.calcSize(hash.len));
    errdefer allocator.free(commitment);
    _ = encoder.encode(commitment, &hash);
    return commitment;
}

pub fn verifyCommitment(
    allocator: std.mem.Allocator,
    commitment_b64: []const u8,
    responder_pubkey_b64: []const u8,
    canonical_start_content: []const u8,
) !bool {
    const expected = try calculateCommitment(allocator, responder_pubkey_b64, canonical_start_content);
    defer allocator.free(expected);
    return std.mem.eql(u8, expected, commitment_b64);
}

fn base64NoPadAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const encoder = std.base64.standard_no_pad.Encoder;
    const output = try allocator.alloc(u8, encoder.calcSize(input.len));
    errdefer allocator.free(output);
    _ = encoder.encode(output, input);
    return output;
}

fn appendOwned(target: *std.ArrayList(u8), allocator: std.mem.Allocator, owned: []u8) !void {
    defer allocator.free(owned);
    try target.appendSlice(allocator, owned);
}

fn encodeMacLegacyInvalidBase64(allocator: std.mem.Allocator, mac_bytes: []const u8) ![]u8 {
    if (mac_bytes.len != std.crypto.auth.hmac.sha2.HmacSha256.mac_length) {
        return error.InvalidMacLength;
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    try appendOwned(&out, allocator, try base64NoPadAlloc(allocator, mac_bytes[0..3]));

    var bytes_from_mac: usize = 2;
    var i: usize = 6;
    while (i < 10) : (i += 3) {
        var chunk: [3]u8 = undefined;
        const out_bytes = out.items;
        const out_start = out_bytes.len - (3 - bytes_from_mac);
        @memcpy(chunk[0 .. 3 - bytes_from_mac], out_bytes[out_start..]);
        @memcpy(chunk[3 - bytes_from_mac ..], mac_bytes[i - bytes_from_mac .. i]);
        try appendOwned(&out, allocator, try base64NoPadAlloc(allocator, &chunk));
        bytes_from_mac -= 1;
    }

    i = 9;
    while (i < 30) : (i += 3) {
        try appendOwned(&out, allocator, try base64NoPadAlloc(allocator, out.items[i .. i + 3]));
    }

    try appendOwned(&out, allocator, try base64NoPadAlloc(allocator, out.items[30..32]));
    return out.toOwnedSlice(allocator);
}

pub fn encodeMacForMethod(
    allocator: std.mem.Allocator,
    mac_method: []const u8,
    mac_bytes: []const u8,
) ![]u8 {
    if (std.mem.eql(u8, mac_method, "hkdf-hmac-sha256")) {
        return encodeMacLegacyInvalidBase64(allocator, mac_bytes);
    }
    if (std.mem.eql(u8, mac_method, "hkdf-hmac-sha256.v2") or
        std.mem.eql(u8, mac_method, "org.matrix.msc3783.hkdf-hmac-sha256"))
    {
        return base64NoPadAlloc(allocator, mac_bytes);
    }
    return error.NoSupportedMac;
}

const SasParty = struct {
    user_id: []const u8,
    device_id: []const u8,
    pubkey_b64: []const u8,
};

fn partySortKeyLessThan(lhs: SasParty, rhs: SasParty) bool {
    const key_cmp = std.mem.order(u8, lhs.pubkey_b64, rhs.pubkey_b64);
    if (key_cmp != .eq) return key_cmp == .lt;

    const user_cmp = std.mem.order(u8, lhs.user_id, rhs.user_id);
    if (user_cmp != .eq) return user_cmp == .lt;

    return std.mem.order(u8, lhs.device_id, rhs.device_id) == .lt;
}

fn buildCanonicalSasInfo(allocator: std.mem.Allocator, input: TestSasInput) ![]u8 {
    _ = input.is_initiator;

    var first = SasParty{
        .user_id = input.our_user_id,
        .device_id = input.our_device_id,
        .pubkey_b64 = input.our_pubkey_b64,
    };
    var second = SasParty{
        .user_id = input.their_user_id,
        .device_id = input.their_device_id,
        .pubkey_b64 = input.their_pubkey_b64,
    };
    if (!partySortKeyLessThan(first, second)) {
        const tmp = first;
        first = second;
        second = tmp;
    }

    return std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_SAS|{s}|{s}|{s}|{s}|{s}|{s}|{s}",
        .{
            first.user_id,
            first.device_id,
            first.pubkey_b64,
            second.user_id,
            second.device_id,
            second.pubkey_b64,
            input.transaction_id,
        },
    );
}

fn buildCanonicalSasInfoFromArgs(allocator: std.mem.Allocator, args: SasInfoArgs) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_SAS{s}{s}{s}{s}{s}{s}{s}",
        .{
            args.initiator_user_id,
            args.initiator_device_id,
            args.initiator_pubkey_b64,
            args.responder_user_id,
            args.responder_device_id,
            args.responder_pubkey_b64,
            args.transaction_id,
        },
    );
}

pub fn buildSasInfo(allocator: std.mem.Allocator, args: SasDerivationArgs) ![]u8 {
    return buildCanonicalSasInfoFromArgs(allocator, .{
        .initiator_user_id = args.initiator_user_id,
        .initiator_device_id = args.initiator_device_id,
        .initiator_pubkey_b64 = args.initiator_pubkey_b64,
        .responder_user_id = args.responder_user_id,
        .responder_device_id = args.responder_device_id,
        .responder_pubkey_b64 = args.responder_pubkey_b64,
        .transaction_id = args.transaction_id,
    });
}

pub fn buildSasInfoString(allocator: std.mem.Allocator, args: SasInfoArgs) ![]u8 {
    return buildCanonicalSasInfoFromArgs(allocator, args);
}

fn deriveSasOkm(allocator: std.mem.Allocator, args: SasDerivationArgs) ![std.crypto.hash.sha2.Sha256.digest_length]u8 {
    const info = try buildCanonicalSasInfoFromArgs(allocator, .{
        .initiator_user_id = args.initiator_user_id,
        .initiator_device_id = args.initiator_device_id,
        .initiator_pubkey_b64 = args.initiator_pubkey_b64,
        .responder_user_id = args.responder_user_id,
        .responder_device_id = args.responder_device_id,
        .responder_pubkey_b64 = args.responder_pubkey_b64,
        .transaction_id = args.transaction_id,
    });
    defer allocator.free(info);

    const salt = [_]u8{0} ** 32;
    var prk: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&prk, args.shared_secret, &salt);

    const t1_input = try allocator.alloc(u8, info.len + 1);
    defer allocator.free(t1_input);
    @memcpy(t1_input[0..info.len], info);
    t1_input[info.len] = 0x01;

    var okm: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&okm, t1_input, &prk);
    return okm;
}

fn appendJsonString(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) !void {
    try buf.append(allocator, '"');
    for (value) |ch| {
        switch (ch) {
            '\\' => try buf.appendSlice(allocator, "\\\\"),
            '"' => try buf.appendSlice(allocator, "\\\""),
            '\n' => try buf.appendSlice(allocator, "\\n"),
            '\r' => try buf.appendSlice(allocator, "\\r"),
            '\t' => try buf.appendSlice(allocator, "\\t"),
            else => try buf.append(allocator, ch),
        }
    }
    try buf.append(allocator, '"');
}

fn appendJsonStringArray(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, values: []const std.json.Value) !void {
    try buf.append(allocator, '[');
    for (values, 0..) |value, index| {
        if (index != 0) try buf.append(allocator, ',');
        const string_value = switch (value) {
            .string => |s| s,
            else => return error.InvalidJsonType,
        };
        try appendJsonString(buf, allocator, string_value);
    }
    try buf.append(allocator, ']');
}

pub fn canonicalizeStartContent(allocator: std.mem.Allocator, start_content: []const u8) ![]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, start_content, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedJson,
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidJsonShape,
    };

    const from_device = switch (root.get("from_device") orelse return error.MissingFromDevice) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    const hashes = switch (root.get("hashes") orelse return error.MissingHashes) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    const protocols = switch (root.get("key_agreement_protocols") orelse return error.MissingKeyAgreementProtocols) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    const macs = switch (root.get("message_authentication_codes") orelse return error.MissingMessageAuthenticationCodes) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    const method = switch (root.get("method") orelse return error.MissingMethod) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    const sas_values = switch (root.get("short_authentication_string") orelse return error.MissingShortAuthenticationString) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    const transaction_id = switch (root.get("transaction_id") orelse return error.MissingTransactionId) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);

    try buf.appendSlice(allocator, "{\"from_device\":");
    try appendJsonString(&buf, allocator, from_device);
    try buf.appendSlice(allocator, ",\"hashes\":");
    try appendJsonStringArray(&buf, allocator, hashes);
    try buf.appendSlice(allocator, ",\"key_agreement_protocols\":");
    try appendJsonStringArray(&buf, allocator, protocols);
    try buf.appendSlice(allocator, ",\"message_authentication_codes\":");
    try appendJsonStringArray(&buf, allocator, macs);
    try buf.appendSlice(allocator, ",\"method\":");
    try appendJsonString(&buf, allocator, method);
    try buf.appendSlice(allocator, ",\"short_authentication_string\":");
    try appendJsonStringArray(&buf, allocator, sas_values);
    try buf.appendSlice(allocator, ",\"transaction_id\":");
    try appendJsonString(&buf, allocator, transaction_id);
    try buf.append(allocator, '}');

    return buf.toOwnedSlice(allocator);
}

pub fn deriveEmoji(allocator: std.mem.Allocator, args: SasDerivationArgs) ![7][]const u8 {
    const okm = try deriveSasOkm(allocator, args);
    return deriveEmojiFromBytes(okm[0..6]);
}

pub fn deriveEmojiFromBytes(sas_bytes: []const u8) [7][]const u8 {
    var bits: u64 = 0;
    for (sas_bytes[0..6]) |byte| {
        bits = (bits << 8) | byte;
    }

    var emoji: [7][]const u8 = undefined;
    var index: usize = 0;
    while (index < 7) : (index += 1) {
        const shift = 42 - (index * 6);
        const value: u6 = @truncate((bits >> @intCast(shift)) & 0x3F);
        emoji[index] = SAS_EMOJI[value];
    }

    return emoji;
}

pub fn deriveDecimal(allocator: std.mem.Allocator, args: SasDerivationArgs) !DecimalSas {
    const okm = try deriveSasOkm(allocator, args);
    return deriveDecimalFromBytes(okm[0..5]);
}

pub fn deriveDecimalFromBytes(okm: []const u8) DecimalSas {
    return .{
        .first = @as(u16, @intCast(((@as(u16, okm[0]) << 5) | (@as(u16, okm[1]) >> 3)) + 1000)),
        .second = @as(u16, @intCast((((@as(u16, okm[1]) & 0x7) << 10) | (@as(u16, okm[2]) << 2) | (@as(u16, okm[3]) >> 6)) + 1000)),
        .third = @as(u16, @intCast((((@as(u16, okm[3]) & 0x3F) << 7) | (@as(u16, okm[4]) >> 1)) + 1000)),
    };
}

pub fn deriveEmojiForTest(allocator: std.mem.Allocator, input: TestSasInput) ![][]const u8 {
    const info = try buildCanonicalSasInfo(allocator, input);
    defer allocator.free(info);

    var hash: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});

    var bits: u64 = 0;
    for (hash[0..6]) |byte| {
        bits = (bits << 8) | byte;
    }

    const list = try allocator.alloc([]const u8, 7);
    var filled: usize = 0;
    errdefer freeEmojiListPartial(allocator, list, filled);

    var i: usize = 0;
    while (i < 7) : (i += 1) {
        const shift = 42 - (i * 6);
        const idx: u6 = @truncate((bits >> @intCast(shift)) & 0x3F);
        list[i] = try std.fmt.allocPrint(allocator, "emoji_{d}", .{idx});
        filled += 1;
    }

    return list;
}

fn freeEmojiListPartial(allocator: std.mem.Allocator, list: [][]const u8, len: usize) void {
    var index: usize = len;
    while (index > 0) {
        index -= 1;
        allocator.free(@constCast(list[index]));
    }
    allocator.free(@constCast(list));
}

pub fn freeEmojiList(allocator: std.mem.Allocator, list: [][]const u8) void {
    freeEmojiListPartial(allocator, list, list.len);
}

pub fn parseAndSelectStartParameters(allocator: std.mem.Allocator, start_content: []const u8) !NegotiatedParameters {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, start_content, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedJson,
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidJsonShape,
    };

    const hashes_value = root.get("hashes") orelse return error.MissingHashes;
    const protocols_value = root.get("key_agreement_protocols") orelse return error.MissingKeyAgreementProtocols;
    const macs_value = root.get("message_authentication_codes") orelse return error.MissingMessageAuthenticationCodes;
    const sas_value = root.get("short_authentication_string") orelse return error.MissingShortAuthenticationString;

    const hashes = switch (hashes_value) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (hashes.len == 0) return error.EmptyArray;

    const protocols = switch (protocols_value) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (protocols.len == 0) return error.EmptyArray;

    const macs = switch (macs_value) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (macs.len == 0) return error.EmptyArray;

    const sas = switch (sas_value) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (sas.len == 0) return error.EmptyArray;

    const method = switch (root.get("method") orelse return error.MissingMethod) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    if (!std.mem.eql(u8, method, "m.sas.v1")) return error.NoSupportedMethod;

    var hash: ?[]const u8 = null;
    const supported_hashes = [_][]const u8{
        "sha256",
    };
    for (supported_hashes) |supported| {
        for (hashes) |hash_value| {
            const candidate = switch (hash_value) {
                .string => |s| s,
                else => return error.InvalidJsonType,
            };
            if (std.mem.eql(u8, candidate, supported)) {
                hash = supported;
                break;
            }
        }
        if (hash != null) break;
    }
    if (hash == null) return error.NoSupportedHash;

    var key_agreement_protocol: ?[]const u8 = null;
    const supported_protocols = [_][]const u8{
        "curve25519-hkdf-sha256",
    };
    for (supported_protocols) |supported| {
        for (protocols) |protocol_value| {
            const candidate = switch (protocol_value) {
                .string => |s| s,
                else => return error.InvalidJsonType,
            };
            if (std.mem.eql(u8, candidate, supported)) {
                key_agreement_protocol = supported;
                break;
            }
        }
        if (key_agreement_protocol != null) break;
    }
    if (key_agreement_protocol == null) return error.NoSupportedKeyAgreementProtocol;

    var message_authentication_code: ?[]const u8 = null;
    const supported_macs = [_][]const u8{
        "hkdf-hmac-sha256.v2",
        "hkdf-hmac-sha256",
        "org.matrix.msc3783.hkdf-hmac-sha256",
    };
    for (supported_macs) |supported| {
        for (macs) |mac_value| {
            const mac = switch (mac_value) {
                .string => |s| s,
                else => return error.InvalidJsonType,
            };
            if (std.mem.eql(u8, mac, supported)) {
                message_authentication_code = supported;
                break;
            }
        }
        if (message_authentication_code != null) break;
    }
    if (message_authentication_code == null) return error.NoSupportedMac;

    var selected_short_authentication_string: ?[]const u8 = null;
    for (sas) |candidate_value| {
        const candidate = switch (candidate_value) {
            .string => |s| s,
            else => return error.InvalidJsonType,
        };
        if (std.mem.eql(u8, candidate, "emoji")) {
            selected_short_authentication_string = "emoji";
            break;
        }
        if (selected_short_authentication_string == null and std.mem.eql(u8, candidate, "decimal")) {
            selected_short_authentication_string = "decimal";
        }
    }
    const selected_sas = selected_short_authentication_string orelse return error.NoSupportedShortAuthenticationString;

    const selected_hash = try allocator.dupe(u8, hash.?);
    errdefer allocator.free(selected_hash);

    const selected_key_agreement_protocol = try allocator.dupe(u8, key_agreement_protocol.?);
    errdefer allocator.free(selected_key_agreement_protocol);

    const selected_message_authentication_code = try allocator.dupe(u8, message_authentication_code.?);
    errdefer allocator.free(selected_message_authentication_code);

    const short_authentication_string = try allocator.dupe(u8, selected_sas);
    errdefer allocator.free(short_authentication_string);

    return .{
        .hash = selected_hash,
        .key_agreement_protocol = selected_key_agreement_protocol,
        .message_authentication_code = selected_message_authentication_code,
        .short_authentication_string = short_authentication_string,
    };
}

pub fn parseAcceptedParameters(allocator: std.mem.Allocator, accept_content: []const u8) !AcceptedParameters {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, accept_content, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedJson,
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidJsonShape,
    };

    const hash = switch (root.get("hash") orelse return error.MissingHash) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    if (!std.mem.eql(u8, hash, "sha256")) return error.NoSupportedHash;

    const key_agreement_protocol = switch (root.get("key_agreement_protocol") orelse return error.MissingKeyAgreementProtocol) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    if (!std.mem.eql(u8, key_agreement_protocol, "curve25519-hkdf-sha256")) return error.NoSupportedKeyAgreementProtocol;

    const method = switch (root.get("method") orelse return error.MissingMethod) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    if (!std.mem.eql(u8, method, "m.sas.v1")) return error.NoSupportedMethod;

    const message_authentication_code = switch (root.get("message_authentication_code") orelse return error.MissingMessageAuthenticationCode) {
        .string => |s| s,
        else => return error.InvalidJsonType,
    };
    const supported_macs = [_][]const u8{
        "hkdf-hmac-sha256.v2",
        "hkdf-hmac-sha256",
        "org.matrix.msc3783.hkdf-hmac-sha256",
    };
    var selected_mac: ?[]const u8 = null;
    for (supported_macs) |supported| {
        if (std.mem.eql(u8, message_authentication_code, supported)) {
            selected_mac = supported;
            break;
        }
    }
    if (selected_mac == null) return error.NoSupportedMac;

    const sas_values = switch (root.get("short_authentication_string") orelse return error.MissingShortAuthenticationString) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (sas_values.len == 0) return error.EmptyArray;

    var selected_sas: ?[]const u8 = null;
    for (sas_values) |value| {
        const candidate = switch (value) {
            .string => |s| s,
            else => return error.InvalidJsonType,
        };
        if (std.mem.eql(u8, candidate, "emoji")) {
            selected_sas = "emoji";
            break;
        }
        if (selected_sas == null and std.mem.eql(u8, candidate, "decimal")) {
            selected_sas = "decimal";
        }
    }
    if (selected_sas == null) return error.NoSupportedShortAuthenticationString;

    const accepted_hash = try allocator.dupe(u8, hash);
    errdefer allocator.free(accepted_hash);
    const accepted_protocol = try allocator.dupe(u8, key_agreement_protocol);
    errdefer allocator.free(accepted_protocol);
    const accepted_mac = try allocator.dupe(u8, selected_mac.?);
    errdefer allocator.free(accepted_mac);
    const accepted_sas = try allocator.dupe(u8, selected_sas.?);
    errdefer allocator.free(accepted_sas);

    return .{
        .hash = accepted_hash,
        .key_agreement_protocol = accepted_protocol,
        .message_authentication_code = accepted_mac,
        .short_authentication_string = accepted_sas,
    };
}

pub fn validateReadyMethods(allocator: std.mem.Allocator, ready_content: []const u8) !void {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ready_content, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedJson,
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidJsonShape,
    };

    const methods_value = root.get("methods") orelse return error.MissingMethods;
    const methods = switch (methods_value) {
        .array => |arr| arr.items,
        else => return error.InvalidJsonType,
    };
    if (methods.len == 0) return error.EmptyArray;

    for (methods) |method_value| {
        const method = switch (method_value) {
            .string => |s| s,
            else => return error.InvalidJsonType,
        };
        if (std.mem.eql(u8, method, "m.sas.v1")) return;
    }

    return error.NoSupportedMethod;
}

pub fn validateReceivedMacContent(
    allocator: std.mem.Allocator,
    mac_content: []const u8,
    expected_transaction_id: []const u8,
) !void {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, mac_content, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedJson,
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidMacPayload,
    };

    const transaction_id = switch (root.get("transaction_id") orelse return error.MissingTransactionId) {
        .string => |s| s,
        else => return error.InvalidMacPayload,
    };
    if (!std.mem.eql(u8, transaction_id, expected_transaction_id)) return error.TransactionIdMismatch;

    const keys = switch (root.get("keys") orelse return error.InvalidMacPayload) {
        .string => |s| s,
        else => return error.InvalidMacPayload,
    };
    if (keys.len == 0) return error.InvalidMacPayload;

    const mac_value = root.get("mac") orelse return error.InvalidMacPayload;
    const macs = switch (mac_value) {
        .object => |obj| obj,
        else => return error.InvalidMacPayload,
    };
    if (macs.count() == 0) return error.InvalidMacPayload;

    var iter = macs.iterator();
    while (iter.next()) |entry| {
        const value = switch (entry.value_ptr.*) {
            .string => |s| s,
            else => return error.InvalidMacPayload,
        };
        if (value.len == 0) return error.InvalidMacPayload;
    }
}

test "canonical start content uses matrix sas values" {
    const canonical = try buildCanonicalStartContent(std.testing.allocator, .{
        .from_device = "OUR_DEV",
        .transaction_id = "txn-init",
    });
    defer std.testing.allocator.free(canonical);

    try std.testing.expectEqualStrings(
        "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}",
        canonical,
    );
}

test "reordered start json is canonicalized before commitment verification" {
    const reordered =
        "{\"transaction_id\":\"txn-init\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"method\":\"m.sas.v1\",\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"hashes\":[\"sha256\"],\"from_device\":\"OUR_DEV\"}";
    const canonical = try canonicalizeStartContent(std.testing.allocator, reordered);
    defer std.testing.allocator.free(canonical);

    try std.testing.expectEqualStrings(
        "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}",
        canonical,
    );

    const commitment = try calculateCommitment(std.testing.allocator, "responder-pubkey-b64", canonical);
    defer std.testing.allocator.free(commitment);
    try std.testing.expect(try verifyCommitment(std.testing.allocator, commitment, "responder-pubkey-b64", canonical));
}

test "commitment verification reuses the captured canonical start content" {
    const responder_pubkey_b64 = "responder-pubkey-b64";

    const canonical_start_content = try buildCanonicalStartContent(std.testing.allocator, .{
        .from_device = "OUR_DEV",
        .transaction_id = "txn-init",
    });
    defer std.testing.allocator.free(canonical_start_content);

    const commitment = try calculateCommitment(
        std.testing.allocator,
        responder_pubkey_b64,
        canonical_start_content,
    );
    defer std.testing.allocator.free(commitment);

    try std.testing.expect(try verifyCommitment(
        std.testing.allocator,
        commitment,
        responder_pubkey_b64,
        canonical_start_content,
    ));
    try std.testing.expect(!(try verifyCommitment(
        std.testing.allocator,
        commitment,
        responder_pubkey_b64,
        "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"emoji\",\"decimal\"],\"transaction_id\":\"txn-init\"}",
    )));
}

test "responder accepts supported parameters from initiator payload" {
    var params = try parseAndSelectStartParameters(std.testing.allocator, "{\"from_device\":\"OTHER_DEV\",\"hashes\":[\"sha512\",\"sha256\"],\"key_agreement_protocols\":[\"curve448-hkdf-sha512\",\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"unsupported\",\"hkdf-hmac-sha256\",\"hkdf-hmac-sha256.v2\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}");
    defer params.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("sha256", params.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", params.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256.v2", params.message_authentication_code);
    try std.testing.expectEqualStrings("emoji", params.short_authentication_string);
}

test "accept parsing keeps non preferred but offered mac and sas choices" {
    var accepted = try parseAcceptedParameters(
        std.testing.allocator,
        "{\"commitment\":\"abc\",\"hash\":\"sha256\",\"key_agreement_protocol\":\"curve25519-hkdf-sha256\",\"message_authentication_code\":\"hkdf-hmac-sha256\",\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\"],\"transaction_id\":\"txn-init\"}",
    );
    defer accepted.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("sha256", accepted.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", accepted.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256", accepted.message_authentication_code);
    try std.testing.expectEqualStrings("decimal", accepted.short_authentication_string);
}

test "start parsing rejects unsupported method values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const start_content =
        "{\"from_device\":\"OTHER_DEV\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\"],\"method\":\"m.key.verification.sas\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(
        error.NoSupportedMethod,
        parseAndSelectStartParameters(allocator, start_content),
    );
}

test "accept parsing rejects unsupported method values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const accept_content =
        "{\"commitment\":\"abc\",\"hash\":\"sha256\",\"key_agreement_protocol\":\"curve25519-hkdf-sha256\",\"message_authentication_code\":\"hkdf-hmac-sha256\",\"method\":\"m.key.verification.sas\",\"short_authentication_string\":[\"decimal\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(
        error.NoSupportedMethod,
        parseAcceptedParameters(allocator, accept_content),
    );
}

test "ready validation rejects methods that do not include sas v1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const ready_content =
        "{\"from_device\":\"OTHER_DEV\",\"methods\":[\"m.qr_code.v1\",\"m.recovery_key.v1\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(
        error.NoSupportedMethod,
        validateReadyMethods(allocator, ready_content),
    );
}

test "ready validation accepts methods that include sas v1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const ready_content =
        "{\"from_device\":\"OTHER_DEV\",\"methods\":[\"m.qr_code.v1\",\"m.sas.v1\"],\"transaction_id\":\"txn-init\"}";

    try validateReadyMethods(allocator, ready_content);
}

test "received mac validation rejects malformed payloads" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const mac_content =
        "{\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(
        error.InvalidMacPayload,
        validateReceivedMacContent(allocator, mac_content, "txn-init"),
    );
}

test "received mac validation rejects transaction id mismatch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const mac_content =
        "{\"keys\":\"key_ids\",\"mac\":{\"ed25519:OTHER\":\"remote-mac\"},\"transaction_id\":\"txn-other\"}";

    try std.testing.expectError(
        error.TransactionIdMismatch,
        validateReceivedMacContent(allocator, mac_content, "txn-init"),
    );
}

test "legacy mac encoding differs from v2 for the same mac bytes" {
    const mac_bytes = [_]u8{
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17,
        0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F,
    };

    const legacy = try encodeMacForMethod(std.testing.allocator, "hkdf-hmac-sha256", &mac_bytes);
    defer std.testing.allocator.free(legacy);

    const v2 = try encodeMacForMethod(std.testing.allocator, "hkdf-hmac-sha256.v2", &mac_bytes);
    defer std.testing.allocator.free(v2);

    try std.testing.expect(!std.mem.eql(u8, legacy, v2));
    try std.testing.expectEqual(@as(usize, 43), legacy.len);
    try std.testing.expectEqual(@as(usize, 43), v2.len);
}

test "production sas derivation is deterministic for canonical session inputs" {
    const shared_secret = "shared-secret-32-bytes-placeholder";

    const emoji = try deriveEmoji(std.testing.allocator, .{
        .shared_secret = shared_secret,
        .initiator_user_id = "@user:example.com",
        .initiator_device_id = "INIT",
        .initiator_pubkey_b64 = "initiator-pubkey-b64",
        .responder_user_id = "@user:example.com",
        .responder_device_id = "RESP",
        .responder_pubkey_b64 = "responder-pubkey-b64",
        .transaction_id = "txn-init",
    });

    const emoji_again = try deriveEmoji(std.testing.allocator, .{
        .shared_secret = shared_secret,
        .initiator_user_id = "@user:example.com",
        .initiator_device_id = "INIT",
        .initiator_pubkey_b64 = "initiator-pubkey-b64",
        .responder_user_id = "@user:example.com",
        .responder_device_id = "RESP",
        .responder_pubkey_b64 = "responder-pubkey-b64",
        .transaction_id = "txn-init",
    });

    for (emoji, emoji_again) |lhs, rhs| {
        try std.testing.expectEqualStrings(lhs, rhs);
    }
}

test "production sas info string uses spec concatenation without separators" {
    const info = try buildCanonicalSasInfoFromArgs(std.testing.allocator, .{
        .initiator_user_id = "@user:example.com",
        .initiator_device_id = "INIT",
        .initiator_pubkey_b64 = "initiator-pubkey-b64",
        .responder_user_id = "@user:example.com",
        .responder_device_id = "RESP",
        .responder_pubkey_b64 = "responder-pubkey-b64",
        .transaction_id = "txn-init",
    });
    defer std.testing.allocator.free(info);

    try std.testing.expectEqualStrings(
        "MATRIX_KEY_VERIFICATION_SAS@user:example.comINITinitiator-pubkey-b64@user:example.comRESPresponder-pubkey-b64txn-init",
        info,
    );
    try std.testing.expect(std.mem.indexOf(u8, info, "|") == null);
}
