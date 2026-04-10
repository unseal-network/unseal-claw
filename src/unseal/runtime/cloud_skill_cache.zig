const std = @import("std");

pub const VersionIdentity = struct {
    skill_id: []const u8,
    manifest_version: []const u8,
    files_manifest_version: []const u8,
};

pub const CloudSkillCache = struct {
    pub fn buildVersionKey(allocator: std.mem.Allocator, identity: VersionIdentity) ![]u8 {
        return std.fmt.allocPrint(
            allocator,
            "{s}--{s}--{s}",
            .{ identity.skill_id, identity.manifest_version, identity.files_manifest_version },
        );
    }

    pub fn publishDirectory(temp_path: []const u8, final_path: []const u8) !void {
        std.fs.renameAbsolute(temp_path, final_path) catch |err| switch (err) {
            error.PathAlreadyExists => return,
            else => return err,
        };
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

    const key = try CloudSkillCache.buildVersionKey(testing.allocator, identity);
    defer testing.allocator.free(key);

    try testing.expectEqualStrings("skill-a--manifest-v2--files-v9", key);
}

test "publish directory renames temp path atomically" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("source");
    try tmp.dir.writeFile(.{ .sub_path = "source/payload.txt", .data = "payload" });

    const base_path = try tmp.dir.realpathAlloc(testing.allocator, ".");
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
