const std = @import("std");
const a2d_types_mod = @import("../a2d/types.zig");
const lease_mod = @import("lease.zig");
const LeaseRecord = lease_mod.RuntimeLeaseRecord;

fn updateBytes(hasher: anytype, bytes: []const u8) void {
    var len_buf: [@sizeOf(u64)]u8 = undefined;
    std.mem.writeInt(u64, &len_buf, @intCast(bytes.len), .little);
    hasher.update(&len_buf);
    hasher.update(bytes);
}

fn updateOptionalBytes(hasher: anytype, bytes: ?[]const u8) void {
    if (bytes) |slice| {
        hasher.update(&[_]u8{1});
        updateBytes(hasher, slice);
    } else {
        hasher.update(&[_]u8{0});
    }
}

fn leaseFileName(allocator: std.mem.Allocator, key: lease_mod.RuntimeLeaseKey) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("unseal.runtime.lease.key.v1");
    updateBytes(&hasher, key.sender_user_id);
    updateBytes(&hasher, key.sender_device_id);
    updateBytes(&hasher, key.agent_id);
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    return std.fmt.allocPrint(allocator, "lease-{s}.json", .{hex[0..]});
}

fn leasePath(allocator: std.mem.Allocator, lease_dir: []const u8, key: lease_mod.RuntimeLeaseKey) ![]u8 {
    const filename = try leaseFileName(allocator, key);
    defer allocator.free(filename);
    return std.fs.path.join(allocator, &.{ lease_dir, filename });
}

fn isLeaseOwnedFileName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "lease-") and std.mem.endsWith(u8, name, ".json");
}

fn loadLease(allocator: std.mem.Allocator, file: std.fs.File) !lease_mod.RuntimeLease {
    const content = try file.readToEndAlloc(allocator, 64 * 1024);
    defer allocator.free(content);

    const parsed = try std.json.parseFromSlice(LeaseRecord, allocator, content, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    return lease_mod.RuntimeLease.fromRecord(allocator, parsed.value);
}

fn writeLeaseFile(allocator: std.mem.Allocator, path: []const u8, record: LeaseRecord) !void {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);

    const json = try std.json.Stringify.valueAlloc(allocator, record, .{});
    defer allocator.free(json);
    try buf.appendSlice(allocator, json);
    try buf.append(allocator, '\n');

    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{path});
    defer allocator.free(tmp_path);

    const tmp_file = try std.fs.createFileAbsolute(tmp_path, .{});
    defer tmp_file.close();
    try tmp_file.writeAll(buf.items);
    tmp_file.sync() catch {};

    std.fs.renameAbsolute(tmp_path, path) catch |err| switch (err) {
        error.FileNotFound => {
            // Final path may not exist yet; direct write below handles that.
            const file = try std.fs.createFileAbsolute(path, .{});
            defer file.close();
            try file.writeAll(buf.items);
        },
        else => {
            std.fs.deleteFileAbsolute(tmp_path) catch {};
            return err;
        },
    };
}

fn writeRawFile(path: []const u8, contents: []const u8) !void {
    const file = try std.fs.createFileAbsolute(path, .{});
    defer file.close();
    try file.writeAll(contents);
}

fn validateContextAssignPayload(payload: a2d_types_mod.ContextAssignCommand) !void {
    if (payload.agent_id.len == 0) return error.InvalidContextAssignAgentId;
    if (payload.provider.len == 0) return error.InvalidContextAssignProvider;
    if (payload.model.len == 0) return error.InvalidContextAssignModel;

    const api_key = payload.api_key orelse return error.InvalidContextAssignApiKey;
    if (api_key.len == 0) return error.InvalidContextAssignApiKey;

    if (payload.expires_at_ms <= 0) return error.InvalidContextAssignExpiresAt;

    if (payload.sts) |sts| {
        if (sts.credentials.access_key_id.len == 0 or
            sts.credentials.secret_access_key.len == 0 or
            sts.credentials.session_token.len == 0 or
            sts.credentials.expiration.len == 0)
        {
            return error.InvalidContextAssignStsCredentials;
        }

        if (sts.s3_config.endpoint.len == 0 or
            sts.s3_config.region.len == 0 or
            sts.s3_config.bucket.len == 0 or
            sts.s3_config.prefix.len == 0)
        {
            return error.InvalidContextAssignStsS3Config;
        }
    }
}

fn normalizeStsJson(allocator: std.mem.Allocator, sts: ?a2d_types_mod.StsPayload) !?[]u8 {
    if (sts) |value| return try std.json.Stringify.valueAlloc(allocator, value, .{});
    return null;
}

fn saveFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    _ = try store.save(lease);
}

fn replaceContentHash(allocator: std.mem.Allocator, lease: *lease_mod.RuntimeLease) !void {
    const new_hash = try lease_mod.RuntimeLease.computeContentHash(allocator, lease.*);
    allocator.free(lease.content_hash);
    lease.content_hash = new_hash;
}

const SaveDecision = enum {
    saved,
    kept_existing,
};

const FreshnessDecision = enum {
    replace_current,
    keep_current,
    idempotent,
};

fn compareLeaseFreshness(
    incoming: lease_mod.RuntimeLease,
    current: lease_mod.RuntimeLease,
) FreshnessDecision {
    // Phase 1 only gets cloud-issued expires_at plus behavior/config fields.
    // assigned_at_ms is stamped from local receipt time, so it cannot
    // distinguish a legitimate same-expiry refresh from a stale replay that
    // arrives later. Until the protocol carries a remote monotonic revision,
    // equal-expiry different-content leases stay ambiguous and we choose to
    // preserve legitimate refreshes instead of pinning stale runtime config.
    if (incoming.expires_at_ms > current.expires_at_ms) return .replace_current;
    if (incoming.expires_at_ms < current.expires_at_ms) return .keep_current;
    if (std.mem.eql(u8, incoming.content_hash, current.content_hash)) return .idempotent;
    return .replace_current;
}

fn loadLeaseForSenderCleanup(
    allocator: std.mem.Allocator,
    path: []const u8,
    file: std.fs.File,
) !?lease_mod.RuntimeLease {
    var lease = loadLease(allocator, file) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            std.fs.deleteFileAbsolute(path) catch {};
            return null;
        },
    };
    errdefer lease.deinit(allocator);

    const expected_hash = try lease_mod.RuntimeLease.computeContentHash(allocator, lease);
    defer allocator.free(expected_hash);
    if (!std.mem.eql(u8, expected_hash, lease.content_hash)) {
        lease.deinit(allocator);
        std.fs.deleteFileAbsolute(path) catch {};
        return null;
    }

    return lease;
}

fn removeOtherSenderPairLeases(self: *LeaseStore, keep_key: lease_mod.RuntimeLeaseKey) !void {
    var dir = std.fs.openDirAbsolute(self.lease_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close();

    var iterator = dir.iterate();
    while (try iterator.next()) |entry| {
        if (entry.kind != .file) continue;
        if (!isLeaseOwnedFileName(entry.name)) continue;

        const path = try std.fs.path.join(self.allocator, &.{ self.lease_dir, entry.name });
        defer self.allocator.free(path);

        const file = std.fs.openFileAbsolute(path, .{}) catch continue;
        defer file.close();

        var lease = (try loadLeaseForSenderCleanup(self.allocator, path, file)) orelse continue;
        defer lease.deinit(self.allocator);

        if (lease.keyMatches(keep_key)) continue;
        if (!std.mem.eql(u8, lease.sender_user_id, keep_key.sender_user_id)) continue;
        if (!std.mem.eql(u8, lease.sender_device_id, keep_key.sender_device_id)) continue;

        std.fs.deleteFileAbsolute(path) catch {};
    }
}

fn loadLeaseValidated(
    allocator: std.mem.Allocator,
    path: []const u8,
    file: std.fs.File,
    expected_key: ?lease_mod.RuntimeLeaseKey,
    now_ms: i64,
) !?lease_mod.RuntimeLease {
    var lease = loadLease(allocator, file) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            std.fs.deleteFileAbsolute(path) catch {};
            return null;
        },
    };
    errdefer lease.deinit(allocator);

    if (expected_key) |key| {
        if (!lease.keyMatches(key)) {
            lease.deinit(allocator);
            std.fs.deleteFileAbsolute(path) catch {};
            return null;
        }
    }

    const expected_hash = try lease_mod.RuntimeLease.computeContentHash(allocator, lease);
    defer allocator.free(expected_hash);
    if (!std.mem.eql(u8, expected_hash, lease.content_hash)) {
        lease.deinit(allocator);
        std.fs.deleteFileAbsolute(path) catch {};
        return null;
    }

    if (lease.isExpired(now_ms)) {
        lease.deinit(allocator);
        std.fs.deleteFileAbsolute(path) catch {};
        return null;
    }

    return lease;
}

pub const LeaseStore = struct {
    allocator: std.mem.Allocator,
    lease_dir: []u8,

    pub fn init(allocator: std.mem.Allocator, lease_dir: []const u8) !LeaseStore {
        if (!std.fs.path.isAbsolute(lease_dir)) return error.InvalidLeaseDir;
        try std.fs.cwd().makePath(lease_dir);
        return .{
            .allocator = allocator,
            .lease_dir = try allocator.dupe(u8, lease_dir),
        };
    }

    pub fn deinit(self: *LeaseStore) void {
        self.allocator.free(self.lease_dir);
        self.* = .{
            .allocator = self.allocator,
            .lease_dir = &.{},
        };
    }

    pub fn save(self: *LeaseStore, lease: lease_mod.RuntimeLease) !SaveDecision {
        const path = try leasePath(self.allocator, self.lease_dir, lease.key());
        defer self.allocator.free(path);

        var lease_copy = try lease.clone(self.allocator);
        defer lease_copy.deinit(self.allocator);
        try replaceContentHash(self.allocator, &lease_copy);

        const now_ms = lease_copy.assigned_at_ms;
        var current = try self.loadActiveForSender(
            self.allocator,
            lease_copy.sender_user_id,
            lease_copy.sender_device_id,
            now_ms,
        );
        defer if (current) |*value| value.deinit(self.allocator);

        if (current) |existing| {
            switch (compareLeaseFreshness(lease_copy, existing)) {
                .replace_current => {},
                .keep_current, .idempotent => return .kept_existing,
            }
        }

        const record = lease_copy.toRecord();
        try writeLeaseFile(self.allocator, path, record);
        try removeOtherSenderPairLeases(self, lease_copy.key());
        return .saved;
    }

    pub fn buildLeaseFromContextAssign(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        lease_id: ?[]const u8,
        payload: a2d_types_mod.ContextAssignCommand,
        now_ms: i64,
    ) !lease_mod.RuntimeLease {
        try validateContextAssignPayload(payload);

        var lease = lease_mod.RuntimeLease{
            .sender_user_id = try allocator.dupe(u8, sender_user_id),
            .sender_device_id = try allocator.dupe(u8, sender_device_id),
            .agent_id = try allocator.dupe(u8, payload.agent_id),
            .lease_id = if (lease_id) |value| try allocator.dupe(u8, value) else try allocator.dupe(u8, ""),
            .provider = try allocator.dupe(u8, payload.provider),
            .model = try allocator.dupe(u8, payload.model),
            .api_key = try allocator.dupe(u8, payload.api_key.?),
            .base_url = if (payload.base_url) |value| try allocator.dupe(u8, value) else null,
            .soul = if (payload.soul) |value| try allocator.dupe(u8, value) else null,
            .sts = try normalizeStsJson(allocator, payload.sts),
            .assigned_at_ms = now_ms,
            .expires_at_ms = payload.expires_at_ms,
            .content_hash = try allocator.dupe(u8, ""),
        };
        errdefer lease.deinit(allocator);
        try replaceContentHash(allocator, &lease);
        return lease;
    }

    pub fn load(self: *LeaseStore, allocator: std.mem.Allocator, key: lease_mod.RuntimeLeaseKey, now_ms: i64) !?lease_mod.RuntimeLease {
        const path = try leasePath(allocator, self.lease_dir, key);
        defer allocator.free(path);

        const file = std.fs.openFileAbsolute(path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer file.close();

        return loadLeaseValidated(allocator, path, file, key, now_ms);
    }

    pub fn invalidate(self: *LeaseStore, key: lease_mod.RuntimeLeaseKey) !void {
        const path = try leasePath(self.allocator, self.lease_dir, key);
        defer self.allocator.free(path);

        std.fs.deleteFileAbsolute(path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    pub fn loadActiveForSender(
        self: *LeaseStore,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        now_ms: i64,
    ) !?lease_mod.RuntimeLease {
        var dir = std.fs.openDirAbsolute(self.lease_dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer dir.close();

        var newest: ?lease_mod.RuntimeLease = null;
        errdefer if (newest) |*value| value.deinit(allocator);

        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            if (entry.kind != .file) continue;
            if (!isLeaseOwnedFileName(entry.name)) continue;

            const path = try std.fs.path.join(allocator, &.{ self.lease_dir, entry.name });
            defer allocator.free(path);

            const file = std.fs.openFileAbsolute(path, .{}) catch continue;
            defer file.close();

            var lease = (try loadLeaseValidated(allocator, path, file, null, now_ms)) orelse continue;
            errdefer lease.deinit(allocator);

            if (!std.mem.eql(u8, lease.sender_user_id, sender_user_id) or
                !std.mem.eql(u8, lease.sender_device_id, sender_device_id))
            {
                lease.deinit(allocator);
                continue;
            }

            if (newest) |*existing| {
                if (lease.assigned_at_ms <= existing.assigned_at_ms) {
                    lease.deinit(allocator);
                    continue;
                }
                existing.deinit(allocator);
                existing.* = lease;
            } else {
                newest = lease;
            }
        }

        return newest;
    }

    pub fn loadActiveForSelector(
        self: *LeaseStore,
        allocator: std.mem.Allocator,
        selector: []const u8,
        now_ms: i64,
    ) !?lease_mod.RuntimeLease {
        var dir = std.fs.openDirAbsolute(self.lease_dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer dir.close();

        var newest: ?lease_mod.RuntimeLease = null;
        errdefer if (newest) |*value| value.deinit(allocator);

        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            if (entry.kind != .file) continue;
            if (!isLeaseOwnedFileName(entry.name)) continue;

            const path = try std.fs.path.join(allocator, &.{ self.lease_dir, entry.name });
            defer allocator.free(path);

            const file = std.fs.openFileAbsolute(path, .{}) catch continue;
            defer file.close();

            var lease = (try loadLeaseValidated(allocator, path, file, null, now_ms)) orelse continue;
            errdefer lease.deinit(allocator);

            if (!std.mem.eql(u8, lease.agent_id, selector) and
                !std.mem.eql(u8, lease.sender_user_id, selector))
            {
                lease.deinit(allocator);
                continue;
            }

            if (newest) |*existing| {
                if (lease.assigned_at_ms <= existing.assigned_at_ms) {
                    lease.deinit(allocator);
                    continue;
                }
                existing.deinit(allocator);
                existing.* = lease;
            } else {
                newest = lease;
            }
        }

        return newest;
    }

    pub fn pruneExpired(self: *LeaseStore, now_ms: i64) !u64 {
        var dir = std.fs.openDirAbsolute(self.lease_dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return 0,
            else => return err,
        };
        defer dir.close();

        var removed: u64 = 0;
        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            if (entry.kind != .file) continue;
            if (!isLeaseOwnedFileName(entry.name)) continue;

            const path = try std.fs.path.join(self.allocator, &.{ self.lease_dir, entry.name });
            defer self.allocator.free(path);

            const file = std.fs.openFileAbsolute(path, .{}) catch continue;
            defer file.close();

            var lease = loadLease(self.allocator, file) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    std.fs.deleteFileAbsolute(path) catch continue;
                    removed += 1;
                    continue;
                },
            };
            defer lease.deinit(self.allocator);

            const expected_hash = lease_mod.RuntimeLease.computeContentHash(self.allocator, lease) catch |err| return err;
            defer self.allocator.free(expected_hash);
            if (!std.mem.eql(u8, expected_hash, lease.content_hash)) {
                std.fs.deleteFileAbsolute(path) catch continue;
                removed += 1;
                continue;
            }
            if (!lease.isExpired(now_ms)) continue;

            std.fs.deleteFileAbsolute(path) catch continue;
            removed += 1;
        }

        return removed;
    }
};

test "LeaseStore round trips lease storage" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    const expected_hash = try lease_mod.RuntimeLease.computeContentHash(testing.allocator, lease);
    defer testing.allocator.free(expected_hash);

    _ = try store.save(lease);

    var loaded = try store.load(testing.allocator, lease.key(), std.time.milliTimestamp());
    try testing.expect(loaded != null);
    defer if (loaded) |*value| value.deinit(testing.allocator);

    try testing.expectEqualStrings("agent-a", loaded.?.agent_id);
    try testing.expectEqualStrings("openai", loaded.?.provider);
    try testing.expectEqualStrings("gpt-4.1", loaded.?.model);
    try testing.expectEqualStrings("test-key", loaded.?.api_key);
    try testing.expectEqualStrings(expected_hash, loaded.?.content_hash);
}

test "LeaseStore.loadActiveForSelector returns freshest lease for agent or sender selector" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var older = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@agent:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "DEVICE-A"),
        .agent_id = try testing.allocator.dupe(u8, "Cloud Agent"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer older.deinit(testing.allocator);
    _ = try store.save(older);

    var newer = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@agent:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "DEVICE-B"),
        .agent_id = try testing.allocator.dupe(u8, "Cloud Agent"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 200,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer newer.deinit(testing.allocator);
    _ = try store.save(newer);

    var by_agent = try store.loadActiveForSelector(testing.allocator, "Cloud Agent", std.time.milliTimestamp());
    try testing.expect(by_agent != null);
    defer if (by_agent) |*value| value.deinit(testing.allocator);
    try testing.expectEqualStrings("DEVICE-B", by_agent.?.sender_device_id);

    var by_user = try store.loadActiveForSelector(testing.allocator, "@agent:example.com", std.time.milliTimestamp());
    try testing.expect(by_user != null);
    defer if (by_user) |*value| value.deinit(testing.allocator);
    try testing.expectEqualStrings("DEVICE-B", by_user.?.sender_device_id);
}

test "LeaseStore init rejects relative lease directories" {
    const testing = std.testing;
    try testing.expectError(error.InvalidLeaseDir, LeaseStore.init(testing.allocator, "relative-lease-cache"));
}

test "LeaseStore.load propagates path allocation failures" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const failing_alloc = failing.allocator();

    const key = lease_mod.RuntimeLeaseKey{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
    };

    try testing.expectError(error.OutOfMemory, store.load(failing_alloc, key, std.time.milliTimestamp()));
}

test "LeaseStore prunes expired lease entries" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() - 1,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    _ = try store.save(lease);
    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));
    var loaded = try store.load(testing.allocator, lease.key(), std.time.milliTimestamp());
    defer if (loaded) |*value| value.deinit(testing.allocator);
    try testing.expect(loaded == null);
}

fn pruneExpiredPreservesLeaseOnOomAtFailIndex(fail_index: usize) !bool {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() - 1,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    const path = try leasePath(testing.allocator, lease_dir, lease.key());
    defer testing.allocator.free(path);
    _ = try store.save(lease);

    const original_allocator = store.allocator;
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
    store.allocator = failing.allocator();
    defer store.allocator = original_allocator;

    const pruned = store.pruneExpired(std.time.milliTimestamp()) catch |err| switch (err) {
        error.OutOfMemory => {
            try std.fs.accessAbsolute(path, .{});
            return true;
        },
        else => return err,
    };

    _ = pruned;
    return false;
}

test "LeaseStore.pruneExpired preserves lease files on OOM" {
    const testing = std.testing;

    var saw_oom = false;
    for (0..16) |fail_index| {
        if (try pruneExpiredPreservesLeaseOnOomAtFailIndex(fail_index)) {
            saw_oom = true;
            break;
        }
    }

    try testing.expect(saw_oom);
}

test "LeaseStore.loadActiveForSender chooses freshest matching lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var older = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-old"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "older"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer older.deinit(testing.allocator);
    var newer = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-new"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "newer"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = older.expires_at_ms + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer newer.deinit(testing.allocator);
    _ = try store.save(older);
    _ = try store.save(newer);

    var loaded = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        std.time.milliTimestamp(),
    );
    defer if (loaded) |*value| value.deinit(testing.allocator);

    try testing.expect(loaded != null);
    try testing.expectEqualStrings("agent-new", loaded.?.agent_id);
}

test "LeaseStore.save removes older active leases for the same sender pair" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var older = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-old"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "old"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer older.deinit(testing.allocator);
    var newer = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-new"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "new"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = older.expires_at_ms + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer newer.deinit(testing.allocator);

    _ = try store.save(older);
    _ = try store.save(newer);

    var active = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        std.time.milliTimestamp(),
    );
    defer if (active) |*value| value.deinit(testing.allocator);

    var old_loaded = try store.load(testing.allocator, older.key(), std.time.milliTimestamp());
    defer if (old_loaded) |*value| value.deinit(testing.allocator);
    var new_loaded = try store.load(testing.allocator, newer.key(), std.time.milliTimestamp());
    defer if (new_loaded) |*value| value.deinit(testing.allocator);

    try testing.expect(active != null);
    try testing.expectEqualStrings("agent-new", active.?.agent_id);
    try testing.expect(old_loaded == null);
    try testing.expect(new_loaded != null);
}

test "LeaseStore.save ignores replayed older lease for the same sender pair" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var current = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-new"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "current"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 120_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer current.deinit(testing.allocator);
    var replay = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-old"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "stale"),
        .sts = null,
        .assigned_at_ms = 200,
        .expires_at_ms = current.expires_at_ms - 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer replay.deinit(testing.allocator);

    try testing.expectEqual(SaveDecision.saved, try store.save(current));
    try testing.expectEqual(SaveDecision.kept_existing, try store.save(replay));

    var active = try store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        std.time.milliTimestamp(),
    );
    defer if (active) |*value| value.deinit(testing.allocator);
    try testing.expect(active != null);
    try testing.expectEqualStrings("agent-new", active.?.agent_id);
    try testing.expectEqualStrings("current", active.?.soul.?);

    var stale_loaded = try store.load(testing.allocator, replay.key(), std.time.milliTimestamp());
    defer if (stale_loaded) |*value| value.deinit(testing.allocator);
    try testing.expect(stale_loaded == null);
}

test "LeaseStore.save replaces lease when expiry matches but content differs" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var current = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "current"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 120_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer current.deinit(testing.allocator);
    var updated = try current.clone(testing.allocator);
    defer updated.deinit(testing.allocator);
    updated.assigned_at_ms = 200;
    testing.allocator.free(updated.provider);
    updated.provider = try testing.allocator.dupe(u8, "anthropic");
    testing.allocator.free(updated.api_key);
    updated.api_key = try testing.allocator.dupe(u8, "test-key-2");
    testing.allocator.free(updated.soul.?);
    updated.soul = try testing.allocator.dupe(u8, "different");

    try testing.expectEqual(SaveDecision.saved, try store.save(current));
    try testing.expectEqual(SaveDecision.saved, try store.save(updated));

    var loaded = try store.load(testing.allocator, updated.key(), std.time.milliTimestamp());
    defer if (loaded) |*value| value.deinit(testing.allocator);
    try testing.expect(loaded != null);
    try testing.expectEqualStrings("anthropic", loaded.?.provider);
    try testing.expectEqualStrings("test-key-2", loaded.?.api_key);
    try testing.expectEqualStrings("different", loaded.?.soul.?);
}

test "LeaseStore.save releases content hash safely on allocation failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, saveFailureImpl, .{});
}

test "LeaseStore.pruneExpired leaves unrelated json files alone" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var owned = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() - 1,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer owned.deinit(testing.allocator);

    const owned_path = try leasePath(testing.allocator, lease_dir, owned.key());
    defer testing.allocator.free(owned_path);
    _ = try store.save(owned);

    const unrelated_path = try std.fs.path.join(testing.allocator, &.{ lease_dir, "other.json" });
    defer testing.allocator.free(unrelated_path);
    try writeRawFile(unrelated_path,
        \\{"sender_user_id":"@other:example.com","sender_device_id":"device-z","agent_id":"agent-z","provider":"openai","model":"gpt-4.1","api_key":"test-key","assigned_at_ms":100,"expires_at_ms":50,"content_hash":"deadbeef"}
    );

    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(owned_path, .{}));
    try std.fs.accessAbsolute(unrelated_path, .{});
}

test "LeaseStore overwrites when content hash changes" {
    const testing = std.testing;

    var lease_a = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder-a"),
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    testing.allocator.free(lease_b.soul.?);
    lease_b.soul = try testing.allocator.dupe(u8, "very helpful");
    lease_b.expires_at_ms = lease_a.expires_at_ms + 60_000;

    const hash_a = try lease_mod.RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try lease_mod.RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);
    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    _ = try store.save(lease_a);
    _ = try store.save(lease_b);

    var loaded = try store.load(testing.allocator, lease_b.key(), std.time.milliTimestamp());
    defer if (loaded) |*value| value.deinit(testing.allocator);
    try testing.expect(loaded != null);
    try testing.expectEqualStrings("very helpful", loaded.?.soul.?);
    try testing.expectEqualStrings(hash_b, loaded.?.content_hash);
}

fn computeLegacyContentHash(allocator: std.mem.Allocator, lease: lease_mod.RuntimeLease) ![]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("unseal.runtime.lease.v1");
    updateBytes(&hasher, lease.sender_user_id);
    updateBytes(&hasher, lease.sender_device_id);
    updateBytes(&hasher, lease.agent_id);
    updateBytes(&hasher, lease.provider);
    updateBytes(&hasher, lease.model);
    updateBytes(&hasher, lease.api_key);
    updateOptionalBytes(&hasher, lease.base_url);
    updateOptionalBytes(&hasher, lease.soul);
    updateOptionalBytes(&hasher, lease.sts);

    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    return allocator.dupe(u8, hex[0..]);
}

test "LeaseStore rejects mismatched sender context at lookup path" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease_a = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder-a"),
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    testing.allocator.free(lease_b.content_hash);
    lease_b.content_hash = &.{};
    testing.allocator.free(lease_b.sender_user_id);
    lease_b.sender_user_id = try testing.allocator.dupe(u8, "@bob:example.com");

    const path = try leasePath(testing.allocator, lease_dir, lease_a.key());
    defer testing.allocator.free(path);

    lease_b.content_hash = try lease_mod.RuntimeLease.computeContentHash(testing.allocator, lease_b);

    try writeLeaseFile(testing.allocator, path, lease_b.toRecord());

    const loaded = try store.load(testing.allocator, lease_a.key(), std.time.milliTimestamp());
    try testing.expect(loaded == null);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore.load self-heals malformed lease file" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    const key = lease_mod.RuntimeLeaseKey{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
    };

    const path = try leasePath(testing.allocator, lease_dir, key);
    defer testing.allocator.free(path);
    try writeRawFile(path, "{not-json}\n");

    const loaded = try store.load(testing.allocator, key, std.time.milliTimestamp());
    try testing.expect(loaded == null);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore.load self-heals schema-invalid lease file" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    const key = lease_mod.RuntimeLeaseKey{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
    };

    const path = try leasePath(testing.allocator, lease_dir, key);
    defer testing.allocator.free(path);
    try writeRawFile(path,
        \\{"sender_user_id":"@alice:example.com","sender_device_id":"device-a","agent_id":"agent-a","provider":"openai"}
    );

    const loaded = try store.load(testing.allocator, key, std.time.milliTimestamp());
    try testing.expect(loaded == null);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore prunes stale hash-version records" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    const stale_hash = try computeLegacyContentHash(testing.allocator, lease);
    testing.allocator.free(lease.content_hash);
    lease.content_hash = stale_hash;

    const path = try leasePath(testing.allocator, lease_dir, lease.key());
    defer testing.allocator.free(path);
    try writeLeaseFile(testing.allocator, path, lease.toRecord());

    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore.pruneExpired removes malformed lease file" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    const key = lease_mod.RuntimeLeaseKey{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
    };

    const path = try leasePath(testing.allocator, lease_dir, key);
    defer testing.allocator.free(path);
    try writeRawFile(path, "{not-json}\n");

    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore.pruneExpired removes schema-invalid lease file" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    const key = lease_mod.RuntimeLeaseKey{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
    };

    const path = try leasePath(testing.allocator, lease_dir, key);
    defer testing.allocator.free(path);
    try writeRawFile(path,
        \\{"sender_user_id":"@alice:example.com","sender_device_id":"device-a","agent_id":"agent-a","provider":"openai"}
    );

    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}

test "LeaseStore treats stale hash-version records as cache misses" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .assigned_at_ms = 100,
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);

    const stale_hash = try computeLegacyContentHash(testing.allocator, lease);
    testing.allocator.free(lease.content_hash);
    lease.content_hash = stale_hash;

    const path = try leasePath(testing.allocator, lease_dir, lease.key());
    defer testing.allocator.free(path);
    try writeLeaseFile(testing.allocator, path, lease.toRecord());

    const loaded = try store.load(testing.allocator, lease.key(), std.time.milliTimestamp());
    try testing.expect(loaded == null);
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(path, .{}));
}
