const std = @import("std");

pub const RoomKeyBackupError = error{
    UnsupportedBackupAlgorithm,
    MissingBackupVersion,
    MissingBackupPublicKey,
    BackupCryptoNotImplemented,
};

pub const BackupVersion = struct {
    version: []u8,
    public_key: []u8,
    trusted: bool,

    pub fn deinit(self: BackupVersion, allocator: std.mem.Allocator) void {
        allocator.free(self.version);
        allocator.free(self.public_key);
    }
};

pub const BackupSessionInput = struct {
    backup_public_key: []const u8,
    backup_private_key: [32]u8,
    room_id: []const u8,
    session_id: []const u8,
    session_key: []const u8,
    sender_key: []const u8,
    sender_signing_key: []const u8,
    first_message_index: u32,
    is_verified: bool,
    forwarded_count: u32,
};

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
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

    const algorithm = getStringField(auth_data, "algorithm") orelse return RoomKeyBackupError.UnsupportedBackupAlgorithm;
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

pub fn buildKeyBackupDataJson(allocator: std.mem.Allocator, input: BackupSessionInput) ![]u8 {
    _ = allocator;
    _ = input;
    return RoomKeyBackupError.BackupCryptoNotImplemented;
}

test "RoomKeyBackup parses supported backup version" {
    const allocator = std.testing.allocator;
    const json =
        \\{
        \\  "version": "7",
        \\  "auth_data": {
        \\    "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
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

test "RoomKeyBackup rejects unsupported backup algorithm" {
    const allocator = std.testing.allocator;
    const json =
        \\{
        \\  "version": "7",
        \\  "auth_data": {
        \\    "algorithm": "m.megolm_backup.v1.invalid",
        \\    "public_key": "test-public-key"
        \\  }
        \\}
    ;

    try std.testing.expectError(RoomKeyBackupError.UnsupportedBackupAlgorithm, parseBackupVersion(allocator, json, false));
}

test "RoomKeyBackup upload payload reports crypto not implemented" {
    const allocator = std.testing.allocator;
    var private_key: [32]u8 = undefined;
    @memset(&private_key, 0);

    const input = BackupSessionInput{
        .backup_public_key = "test-public-key",
        .backup_private_key = private_key,
        .room_id = "!room:example.com",
        .session_id = "session-id",
        .session_key = "session-key",
        .sender_key = "sender-key",
        .sender_signing_key = "sender-signing-key",
        .first_message_index = 0,
        .is_verified = false,
        .forwarded_count = 0,
    };

    try std.testing.expectError(RoomKeyBackupError.BackupCryptoNotImplemented, buildKeyBackupDataJson(allocator, input));
}
