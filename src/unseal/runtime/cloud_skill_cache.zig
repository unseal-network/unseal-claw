const std = @import("std");
const std_compat = @import("compat");

const VERSION_KEY_DOMAIN = "unseal.runtime.cloud_skill_cache.version.v1";

fn updateLengthPrefixedBytes(hasher: anytype, bytes: []const u8) void {
    var len_buf: [@sizeOf(u64)]u8 = undefined;
    std.mem.writeInt(u64, &len_buf, @intCast(bytes.len), .little);
    hasher.update(&len_buf);
    hasher.update(bytes);
}

pub const VersionIdentity = struct {
    skill_id: []const u8,
    manifest_version: []const u8,
    files_manifest_version: []const u8,
};

pub const CloudSkillCache = struct {
    pub fn buildVersionKey(allocator: std.mem.Allocator, identity: VersionIdentity) ![]u8 {
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update(VERSION_KEY_DOMAIN);
        updateLengthPrefixedBytes(&hasher, identity.skill_id);
        updateLengthPrefixedBytes(&hasher, identity.manifest_version);
        updateLengthPrefixedBytes(&hasher, identity.files_manifest_version);
        hasher.final(&digest);

        const hex = std.fmt.bytesToHex(digest, .lower);
        return allocator.dupe(u8, hex[0..]);
    }

    pub fn publishDirectory(temp_path: []const u8, final_path: []const u8) !void {
        try std.fs.renameAbsolute(temp_path, final_path);
    }

    pub fn cacheRoot(allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {
        return std.fs.path.join(allocator, &.{ home_dir, ".nullclaw", "cache", "cloud-skills" });
    }
};

test "build version key is stable" {
    const testing = std.testing;
    const identity = VersionIdentity{
        .skill_id = "skill-a",
        .manifest_version = "manifest-v2",
        .files_manifest_version = "files-v9",
    };

    const key_a = try CloudSkillCache.buildVersionKey(testing.allocator, identity);
    defer testing.allocator.free(key_a);
    const key_b = try CloudSkillCache.buildVersionKey(testing.allocator, identity);
    defer testing.allocator.free(key_b);

    try testing.expectEqualStrings(key_a, key_b);
    try testing.expectEqual(@as(usize, std.crypto.hash.sha2.Sha256.digest_length * 2), key_a.len);
}

test "build version key separates delimiter-bearing inputs" {
    const testing = std.testing;
    const identity_a = VersionIdentity{
        .skill_id = "skill--a",
        .manifest_version = "manifest",
        .files_manifest_version = "version",
    };
    const identity_b = VersionIdentity{
        .skill_id = "skill",
        .manifest_version = "a--manifest",
        .files_manifest_version = "version",
    };

    const key_a = try CloudSkillCache.buildVersionKey(testing.allocator, identity_a);
    defer testing.allocator.free(key_a);
    const key_b = try CloudSkillCache.buildVersionKey(testing.allocator, identity_b);
    defer testing.allocator.free(key_b);

    try testing.expect(!std.mem.eql(u8, key_a, key_b));
}

test "publish directory renames temp path atomically" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("source");
    try tmp.dir.writeFile(.{ .sub_path = "source/payload.txt", .data = "payload" });

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const temp_path = try std.fs.path.join(testing.allocator, &.{ base_path, "source" });
    defer testing.allocator.free(temp_path);
    const final_path = try std.fs.path.join(testing.allocator, &.{ base_path, "published" });
    defer testing.allocator.free(final_path);

    try CloudSkillCache.publishDirectory(temp_path, final_path);

    const published = try tmp.dir.readFileAlloc(testing.allocator, "published/payload.txt", 1024);
    defer testing.allocator.free(published);
    try testing.expectEqualStrings("payload", published);
}

test "cache root joins home directory and cloud skill cache path" {
    const testing = std.testing;
    const root = try CloudSkillCache.cacheRoot(testing.allocator, "/home/tester");
    defer testing.allocator.free(root);

    try testing.expectEqualStrings("/home/tester/.nullclaw/cache/cloud-skills", root);
}
