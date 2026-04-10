const std = @import("std");
const cache_mod = @import("cloud_skill_cache.zig");

pub const MaterializeFn = *const fn (
    ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    temp_dir_path: []const u8,
) anyerror!void;

pub const MaterializeRequest = struct {
    skill_id: []const u8,
    manifest_version: []const u8,
    files_manifest_version: []const u8,
    materialize_ctx: ?*anyopaque = null,
    materialize_fn: MaterializeFn,
};

pub const CloudSkillMaterializer = struct {
    allocator: std.mem.Allocator,
    cache_root: []u8,

    pub fn init(allocator: std.mem.Allocator, cache_root: []const u8) !CloudSkillMaterializer {
        return .{
            .allocator = allocator,
            .cache_root = try allocator.dupe(u8, cache_root),
        };
    }

    pub fn deinit(self: *CloudSkillMaterializer) void {
        self.allocator.free(self.cache_root);
        self.* = undefined;
    }

    pub fn ensureMaterialized(self: *CloudSkillMaterializer, request: MaterializeRequest) ![]u8 {
        const paths = try versionedCachePath(self.allocator, self.cache_root, request);
        defer {
            self.allocator.free(paths.version_key);
            self.allocator.free(paths.final_path);
            self.allocator.free(paths.temp_path);
        }

        if (std.fs.accessAbsolute(paths.final_path, .{})) {
            return self.allocator.dupe(u8, paths.final_path);
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        }

        const final_parent = std.fs.path.dirname(paths.final_path) orelse return error.InvalidPath;
        try std.fs.cwd().makePath(final_parent);

        std.fs.deleteTreeAbsolute(paths.temp_path) catch {};
        try std.fs.cwd().makePath(paths.temp_path);
        errdefer std.fs.deleteTreeAbsolute(paths.temp_path) catch {};

        try request.materialize_fn(request.materialize_ctx, self.allocator, paths.temp_path);
        try validateMaterializedSkill(self.allocator, paths.temp_path);
        try cache_mod.CloudSkillCache.publishDirectory(paths.temp_path, paths.final_path);

        return self.allocator.dupe(u8, paths.final_path);
    }
};

const MaterializeCallState = struct {
    calls: usize = 0,
    write_skill_md: bool = false,

    fn materialize(ctx: ?*anyopaque, _: std.mem.Allocator, temp_dir_path: []const u8) !void {
        const state: *MaterializeCallState = @ptrCast(@alignCast(ctx orelse return error.MissingMaterializeState));
        state.calls += 1;

        if (!state.write_skill_md) return;

        const skill_md_path = try std.fs.path.join(std.testing.allocator, &.{ temp_dir_path, "SKILL.md" });
        defer std.testing.allocator.free(skill_md_path);

        const file = try std.fs.createFileAbsolute(skill_md_path, .{});
        defer file.close();
        try file.writeAll("# Cloud Skill\n");
    }
};

fn versionedCachePath(
    allocator: std.mem.Allocator,
    cache_root: []const u8,
    request: MaterializeRequest,
) !struct { version_key: []u8, final_path: []u8, temp_path: []u8 } {
    const version_key = try cache_mod.CloudSkillCache.buildVersionKey(allocator, .{
        .skill_id = request.skill_id,
        .manifest_version = request.manifest_version,
        .files_manifest_version = request.files_manifest_version,
    });
    errdefer allocator.free(version_key);

    const final_path = try std.fs.path.join(allocator, &.{ cache_root, request.skill_id, version_key });
    errdefer allocator.free(final_path);

    const temp_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{final_path});
    errdefer allocator.free(temp_path);

    return .{
        .version_key = version_key,
        .final_path = final_path,
        .temp_path = temp_path,
    };
}

fn makePathAbsolute(path: []const u8) !void {
    try std.fs.cwd().makePath(path);
}

fn validateMaterializedSkill(allocator: std.mem.Allocator, temp_dir_path: []const u8) !void {
    const skill_md_path = try std.fs.path.join(allocator, &.{ temp_dir_path, "SKILL.md" });
    defer allocator.free(skill_md_path);

    std.fs.accessAbsolute(skill_md_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return error.InvalidCloudSkillMaterialization,
        else => return err,
    };
}

test "cache hit path reuses the existing versioned cache location" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{};
    const request = MaterializeRequest{
        .skill_id = "cloud-docs",
        .manifest_version = "manifest-v1",
        .files_manifest_version = "files-v1",
        .materialize_ctx = &state,
        .materialize_fn = MaterializeCallState.materialize,
    };

    const paths = try versionedCachePath(testing.allocator, cache_root, request);
    defer {
        testing.allocator.free(paths.version_key);
        testing.allocator.free(paths.final_path);
        testing.allocator.free(paths.temp_path);
    }

    try makePathAbsolute(paths.final_path);
    const existing_skill_md = try std.fs.path.join(testing.allocator, &.{ paths.final_path, "SKILL.md" });
    defer testing.allocator.free(existing_skill_md);
    const file = try std.fs.createFileAbsolute(existing_skill_md, .{});
    defer file.close();
    try file.writeAll("# Cached Skill\n");

    const materialized_path = try materializer.ensureMaterialized(request);
    defer testing.allocator.free(materialized_path);

    try testing.expectEqualStrings(paths.final_path, materialized_path);
    try testing.expectEqual(@as(usize, 0), state.calls);
}

test "validation failure removes temp directory and rejects invalid materialization" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = false };
    const request = MaterializeRequest{
        .skill_id = "cloud-docs",
        .manifest_version = "manifest-v1",
        .files_manifest_version = "files-v1",
        .materialize_ctx = &state,
        .materialize_fn = MaterializeCallState.materialize,
    };

    const paths = try versionedCachePath(testing.allocator, cache_root, request);
    defer {
        testing.allocator.free(paths.version_key);
        testing.allocator.free(paths.final_path);
        testing.allocator.free(paths.temp_path);
    }

    // Regression: invalid cloud materializations must not leave temp directories behind.
    try testing.expectError(error.InvalidCloudSkillMaterialization, materializer.ensureMaterialized(request));
    try testing.expectEqual(@as(usize, 1), state.calls);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(paths.temp_path, .{}));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(paths.final_path, .{}));
}
