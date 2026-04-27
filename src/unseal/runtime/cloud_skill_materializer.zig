const std = @import("std");
const std_compat = @import("compat");
const cache_mod = @import("cloud_skill_cache.zig");

var materialization_attempt_nonce = std.atomic.Value(u64).init(0);
var delete_tree_override: ?DeleteTreeFn = null;
var publish_directory_override: ?PublishDirectoryFn = null;

pub const MaterializeFn = *const fn (
    ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    temp_dir_path: []const u8,
) anyerror!void;

const DeleteTreeFn = *const fn (path: []const u8) anyerror!void;
const PublishDirectoryFn = *const fn (temp_path: []const u8, final_path: []const u8) anyerror!void;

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
            validateMaterializedSkill(self.allocator, paths.final_path) catch |err| switch (err) {
                error.InvalidCloudSkillMaterialization => {
                    try deleteTreeAbsolute(paths.final_path);
                },
                else => return err,
            };

            if (std.fs.accessAbsolute(paths.final_path, .{})) {
                return self.allocator.dupe(u8, paths.final_path);
            } else |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            }
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        }

        const final_parent = std.fs.path.dirname(paths.final_path) orelse return error.InvalidPath;
        try std_compat.fs.cwd().makePath(final_parent);

        std.fs.deleteTreeAbsolute(paths.temp_path) catch {};
        try std_compat.fs.cwd().makePath(paths.temp_path);
        errdefer std.fs.deleteTreeAbsolute(paths.temp_path) catch {};

        try request.materialize_fn(request.materialize_ctx, self.allocator, paths.temp_path);
        try validateMaterializedSkill(self.allocator, paths.temp_path);
        publishDirectory(paths.temp_path, paths.final_path) catch |err| switch (err) {
            error.PathAlreadyExists => {
                try validateMaterializedSkill(self.allocator, paths.final_path);
            },
            else => return err,
        };

        return self.allocator.dupe(u8, paths.final_path);
    }
};

const MaterializeCallState = struct {
    calls: usize = 0,
    write_skill_md: bool = false,
    temp_dir_paths: std.ArrayListUnmanaged([]u8) = .empty,

    fn deinit(self: *MaterializeCallState, allocator: std.mem.Allocator) void {
        for (self.temp_dir_paths.items) |path| allocator.free(path);
        self.temp_dir_paths.deinit(allocator);
        self.* = undefined;
    }

    fn materialize(ctx: ?*anyopaque, allocator: std.mem.Allocator, temp_dir_path: []const u8) !void {
        const state: *MaterializeCallState = @ptrCast(@alignCast(ctx orelse return error.MissingMaterializeState));
        state.calls += 1;
        try state.temp_dir_paths.append(allocator, try allocator.dupe(u8, temp_dir_path));

        if (!state.write_skill_md) return;

        const skill_md_path = try std.fs.path.join(allocator, &.{ temp_dir_path, "SKILL.md" });
        defer allocator.free(skill_md_path);

        const file = try std.fs.createFileAbsolute(skill_md_path, .{});
        defer file.close();
        try file.writeAll("# Cloud Skill\n");
    }
};

const DeleteFailureState = struct {
    calls: usize = 0,
};

var delete_failure_state: ?*DeleteFailureState = null;

fn deleteTreeFailing(path: []const u8) !void {
    _ = path;
    const state = delete_failure_state orelse return error.MissingDeleteFailureState;
    state.calls += 1;
    return error.PermissionDenied;
}

const PublishConflictState = struct {
    allocator: std.mem.Allocator,
    calls: usize = 0,
};

var publish_conflict_state: ?*PublishConflictState = null;

fn publishDirectoryWithConflict(temp_path: []const u8, final_path: []const u8) !void {
    _ = temp_path;
    const state = publish_conflict_state orelse return error.MissingPublishConflictState;
    state.calls += 1;

    try makePathAbsolute(final_path);
    const skill_md_path = try std.fs.path.join(state.allocator, &.{ final_path, "SKILL.md" });
    defer state.allocator.free(skill_md_path);

    const file = try std.fs.createFileAbsolute(skill_md_path, .{});
    defer file.close();
    try file.writeAll("# Winner Skill\n");

    return error.PathAlreadyExists;
}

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

    const attempt_id = materialization_attempt_nonce.fetchAdd(1, .monotonic);
    const temp_path = try std.fmt.allocPrint(allocator, "{s}.tmp.{d}.{d}", .{ final_path, std.c.getpid(), attempt_id });
    errdefer allocator.free(temp_path);

    return .{
        .version_key = version_key,
        .final_path = final_path,
        .temp_path = temp_path,
    };
}

fn makePathAbsolute(path: []const u8) !void {
    try std_compat.fs.cwd().makePath(path);
}

fn deleteTreeAbsolute(path: []const u8) !void {
    if (delete_tree_override) |override| {
        return override(path);
    }
    return std.fs.deleteTreeAbsolute(path);
}

fn publishDirectory(temp_path: []const u8, final_path: []const u8) !void {
    if (publish_directory_override) |override| {
        return override(temp_path, final_path);
    }
    return cache_mod.CloudSkillCache.publishDirectory(temp_path, final_path);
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

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{};
    defer state.deinit(testing.allocator);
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

test "cache hit path revalidates cached skill root before returning success" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = true };
    defer state.deinit(testing.allocator);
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

    const materialized_path = try materializer.ensureMaterialized(request);
    defer testing.allocator.free(materialized_path);

    try testing.expectEqualStrings(paths.final_path, materialized_path);
    try testing.expectEqual(@as(usize, 1), state.calls);
    const cached_skill_md = try std.fs.path.join(testing.allocator, &.{ paths.final_path, "SKILL.md" });
    defer testing.allocator.free(cached_skill_md);
    try std.fs.accessAbsolute(cached_skill_md, .{});
}

test "validation failure removes temp directory and rejects invalid materialization" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = false };
    defer state.deinit(testing.allocator);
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
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(paths.final_path, .{}));
    try testing.expectEqual(@as(usize, 1), state.temp_dir_paths.items.len);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(state.temp_dir_paths.items[0], .{}));
}

test "cache miss materializes successfully and next call reuses published cache" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = true };
    defer state.deinit(testing.allocator);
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

    const first_path = try materializer.ensureMaterialized(request);
    defer testing.allocator.free(first_path);
    try testing.expectEqualStrings(paths.final_path, first_path);
    try testing.expectEqual(@as(usize, 1), state.calls);

    const cached_skill_md = try std.fs.path.join(testing.allocator, &.{ paths.final_path, "SKILL.md" });
    defer testing.allocator.free(cached_skill_md);
    try std.fs.accessAbsolute(cached_skill_md, .{});

    const second_path = try materializer.ensureMaterialized(request);
    defer testing.allocator.free(second_path);
    try testing.expectEqualStrings(paths.final_path, second_path);
    try testing.expectEqual(@as(usize, 1), state.calls);
}

test "invalid materialization uses a unique temp directory per attempt" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = false };
    defer state.deinit(testing.allocator);
    const request = MaterializeRequest{
        .skill_id = "cloud-docs",
        .manifest_version = "manifest-v1",
        .files_manifest_version = "files-v1",
        .materialize_ctx = &state,
        .materialize_fn = MaterializeCallState.materialize,
    };

    try testing.expectError(error.InvalidCloudSkillMaterialization, materializer.ensureMaterialized(request));
    try testing.expectError(error.InvalidCloudSkillMaterialization, materializer.ensureMaterialized(request));

    try testing.expectEqual(@as(usize, 2), state.calls);
    try testing.expectEqual(@as(usize, 2), state.temp_dir_paths.items.len);
    try testing.expect(!std.mem.eql(u8, state.temp_dir_paths.items[0], state.temp_dir_paths.items[1]));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(state.temp_dir_paths.items[0], .{}));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(state.temp_dir_paths.items[1], .{}));
}

test "stale cache invalidation failure does not return lingering invalid cache as success" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = true };
    defer state.deinit(testing.allocator);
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

    var delete_state = DeleteFailureState{};
    delete_failure_state = &delete_state;
    delete_tree_override = deleteTreeFailing;
    defer {
        delete_tree_override = null;
        delete_failure_state = null;
    }

    try testing.expectError(error.PermissionDenied, materializer.ensureMaterialized(request));
    try testing.expectEqual(@as(usize, 1), delete_state.calls);
    try testing.expectEqual(@as(usize, 0), state.calls);
    try std.fs.accessAbsolute(paths.final_path, .{});
}

test "concurrent publish winner is treated as a valid materialization success" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base_path);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ base_path, "cache" });
    defer testing.allocator.free(cache_root);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, cache_root);
    defer materializer.deinit();

    var state = MaterializeCallState{ .write_skill_md = true };
    defer state.deinit(testing.allocator);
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

    var conflict_state = PublishConflictState{ .allocator = testing.allocator };
    publish_conflict_state = &conflict_state;
    publish_directory_override = publishDirectoryWithConflict;
    defer {
        publish_directory_override = null;
        publish_conflict_state = null;
    }

    const materialized_path = try materializer.ensureMaterialized(request);
    defer testing.allocator.free(materialized_path);

    try testing.expectEqualStrings(paths.final_path, materialized_path);
    try testing.expectEqual(@as(usize, 1), conflict_state.calls);
    try testing.expectEqual(@as(usize, 1), state.calls);

    const cached_skill_md = try std.fs.path.join(testing.allocator, &.{ paths.final_path, "SKILL.md" });
    defer testing.allocator.free(cached_skill_md);
    try std.fs.accessAbsolute(cached_skill_md, .{});
}
