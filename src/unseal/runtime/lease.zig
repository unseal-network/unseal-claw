const std = @import("std");
const runtime_access = @import("../../runtime_access.zig");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| {
        return try allocator.dupe(u8, slice);
    }
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
}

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

fn updateInt64(hasher: anytype, value: i64) void {
    var buf: [@sizeOf(i64)]u8 = undefined;
    std.mem.writeInt(i64, &buf, value, .little);
    hasher.update(&buf);
}

fn emptyRuntimeLease() RuntimeLease {
    return .{
        .sender_user_id = &.{},
        .sender_device_id = &.{},
        .agent_id = &.{},
        .lease_id = &.{},
        .provider = &.{},
        .model = &.{},
        .api_key = &.{},
        .base_url = null,
        .soul = null,
        .sts = null,
        .runtime_access_override_json = null,
        .assigned_at_ms = 0,
        .expires_at_ms = 0,
        .content_hash = &.{},
    };
}

fn cloneFailureImpl(allocator: std.mem.Allocator) !void {
    const test_allocator = std.testing.allocator;
    var lease = RuntimeLease{
        .sender_user_id = try test_allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try test_allocator.dupe(u8, "device-a"),
        .agent_id = try test_allocator.dupe(u8, "agent-a"),
        .lease_id = try test_allocator.dupe(u8, "lease-a"),
        .provider = try test_allocator.dupe(u8, "openai"),
        .model = try test_allocator.dupe(u8, "gpt-4.1"),
        .api_key = try test_allocator.dupe(u8, "test-key"),
        .base_url = try test_allocator.dupe(u8, "https://api.example.com"),
        .soul = try test_allocator.dupe(u8, "helpful"),
        .sts = try test_allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = 200,
        .content_hash = try test_allocator.dupe(u8, "hash"),
    };
    defer lease.deinit(test_allocator);

    var clone = try lease.clone(allocator);
    defer clone.deinit(allocator);
}

fn fromRecordFailureImpl(allocator: std.mem.Allocator) !void {
    const record = RuntimeLeaseRecord{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
        .agent_id = "agent-a",
        .lease_id = "lease-a",
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
        .sts = "{\"role\":\"device\"}",
        .assigned_at_ms = 100,
        .expires_at_ms = 200,
        .content_hash = "hash",
    };

    var lease = try RuntimeLease.fromRecord(allocator, record);
    defer lease.deinit(allocator);
}

pub const RuntimeLeaseKey = struct {
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    agent_id: []const u8,
};

pub const RuntimeLeaseRecord = struct {
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    agent_id: []const u8,
    lease_id: []const u8 = "",
    provider: []const u8,
    model: []const u8,
    api_key: []const u8,
    base_url: ?[]const u8 = null,
    soul: ?[]const u8 = null,
    sts: ?[]const u8 = null,
    runtime_access_override_json: ?[]const u8 = null,
    assigned_at_ms: i64,
    expires_at_ms: i64,
    content_hash: []const u8,
};

pub const RuntimeLease = struct {
    sender_user_id: []u8,
    sender_device_id: []u8,
    agent_id: []u8,
    lease_id: []u8 = &.{},
    provider: []u8,
    model: []u8,
    api_key: []u8,
    base_url: ?[]u8,
    soul: ?[]u8,
    sts: ?[]u8,
    runtime_access_override_json: ?[]u8 = null,
    assigned_at_ms: i64,
    expires_at_ms: i64,
    content_hash: []u8,

    pub fn deinit(self: *RuntimeLease, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
        allocator.free(self.agent_id);
        allocator.free(self.lease_id);
        allocator.free(self.provider);
        allocator.free(self.model);
        allocator.free(self.api_key);
        freeOptional(allocator, self.base_url);
        freeOptional(allocator, self.soul);
        freeOptional(allocator, self.sts);
        freeOptional(allocator, self.runtime_access_override_json);
        allocator.free(self.content_hash);
        self.* = emptyRuntimeLease();
    }

    pub fn clone(self: RuntimeLease, allocator: std.mem.Allocator) !RuntimeLease {
        var lease_copy = emptyRuntimeLease();
        errdefer lease_copy.deinit(allocator);

        lease_copy.sender_user_id = try allocator.dupe(u8, self.sender_user_id);
        lease_copy.sender_device_id = try allocator.dupe(u8, self.sender_device_id);
        lease_copy.agent_id = try allocator.dupe(u8, self.agent_id);
        lease_copy.lease_id = try allocator.dupe(u8, self.lease_id);
        lease_copy.provider = try allocator.dupe(u8, self.provider);
        lease_copy.model = try allocator.dupe(u8, self.model);
        lease_copy.api_key = try allocator.dupe(u8, self.api_key);
        lease_copy.base_url = try dupeOptional(allocator, self.base_url);
        lease_copy.soul = try dupeOptional(allocator, self.soul);
        lease_copy.sts = try dupeOptional(allocator, self.sts);
        lease_copy.runtime_access_override_json = try dupeOptional(allocator, self.runtime_access_override_json);
        lease_copy.assigned_at_ms = self.assigned_at_ms;
        lease_copy.expires_at_ms = self.expires_at_ms;
        lease_copy.content_hash = try allocator.dupe(u8, self.content_hash);
        return lease_copy;
    }

    pub fn key(self: RuntimeLease) RuntimeLeaseKey {
        return .{
            .sender_user_id = self.sender_user_id,
            .sender_device_id = self.sender_device_id,
            .agent_id = self.agent_id,
        };
    }

    pub fn isExpired(self: RuntimeLease, now_ms: i64) bool {
        return self.expires_at_ms <= now_ms;
    }

    pub fn keyMatches(self: RuntimeLease, runtime_key: RuntimeLeaseKey) bool {
        return std.mem.eql(u8, self.sender_user_id, runtime_key.sender_user_id) and
            std.mem.eql(u8, self.sender_device_id, runtime_key.sender_device_id) and
            std.mem.eql(u8, self.agent_id, runtime_key.agent_id);
    }

    pub fn computeContentHash(allocator: std.mem.Allocator, lease: RuntimeLease) ![]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("unseal.runtime.lease.v2");
        updateBytes(&hasher, lease.sender_user_id);
        updateBytes(&hasher, lease.sender_device_id);
        updateBytes(&hasher, lease.agent_id);
        updateBytes(&hasher, lease.lease_id);
        updateBytes(&hasher, lease.provider);
        updateBytes(&hasher, lease.model);
        updateBytes(&hasher, lease.api_key);
        updateOptionalBytes(&hasher, lease.base_url);
        updateOptionalBytes(&hasher, lease.soul);
        updateOptionalBytes(&hasher, lease.sts);
        if (lease.runtime_access_override_json) |value| {
            const canonical = try runtime_access.canonicalizeAccessOverrideJson(allocator, value);
            defer allocator.free(canonical.?);
            hasher.update("runtime_access_override_json");
            updateBytes(&hasher, canonical.?);
        }
        updateInt64(&hasher, lease.expires_at_ms);

        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        hasher.final(&digest);
        const hex = std.fmt.bytesToHex(digest, .lower);
        return allocator.dupe(u8, hex[0..]);
    }

    pub fn toRecord(self: RuntimeLease) RuntimeLeaseRecord {
        return .{
            .sender_user_id = self.sender_user_id,
            .sender_device_id = self.sender_device_id,
            .agent_id = self.agent_id,
            .lease_id = self.lease_id,
            .provider = self.provider,
            .model = self.model,
            .api_key = self.api_key,
            .base_url = self.base_url,
            .soul = self.soul,
            .sts = self.sts,
            .runtime_access_override_json = self.runtime_access_override_json,
            .assigned_at_ms = self.assigned_at_ms,
            .expires_at_ms = self.expires_at_ms,
            .content_hash = self.content_hash,
        };
    }

    pub fn fromRecord(allocator: std.mem.Allocator, record: RuntimeLeaseRecord) !RuntimeLease {
        var lease = emptyRuntimeLease();
        errdefer lease.deinit(allocator);

        lease.sender_user_id = try allocator.dupe(u8, record.sender_user_id);
        lease.sender_device_id = try allocator.dupe(u8, record.sender_device_id);
        lease.agent_id = try allocator.dupe(u8, record.agent_id);
        lease.lease_id = try allocator.dupe(u8, record.lease_id);
        lease.provider = try allocator.dupe(u8, record.provider);
        lease.model = try allocator.dupe(u8, record.model);
        lease.api_key = try allocator.dupe(u8, record.api_key);
        lease.base_url = try dupeOptional(allocator, record.base_url);
        lease.soul = try dupeOptional(allocator, record.soul);
        lease.sts = try dupeOptional(allocator, record.sts);
        lease.runtime_access_override_json = try dupeOptional(allocator, record.runtime_access_override_json);
        lease.assigned_at_ms = record.assigned_at_ms;
        lease.expires_at_ms = record.expires_at_ms;
        lease.content_hash = try allocator.dupe(u8, record.content_hash);
        return lease;
    }
};

test "RuntimeLease content hash changes when lease content changes" {
    const testing = std.testing;

    var base = RuntimeLease{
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
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer base.deinit(testing.allocator);

    var changed = try base.clone(testing.allocator);
    defer changed.deinit(testing.allocator);
    testing.allocator.free(changed.soul.?);
    changed.soul = try testing.allocator.dupe(u8, "very helpful");

    const base_hash = try RuntimeLease.computeContentHash(testing.allocator, base);
    defer testing.allocator.free(base_hash);
    const changed_hash = try RuntimeLease.computeContentHash(testing.allocator, changed);
    defer testing.allocator.free(changed_hash);

    try testing.expect(!std.mem.eql(u8, base_hash, changed_hash));
}

test "RuntimeLease content hash ignores local assigned_at timestamp" {
    const testing = std.testing;

    var lease = RuntimeLease{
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
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer lease.deinit(testing.allocator);

    var replay = try lease.clone(testing.allocator);
    defer replay.deinit(testing.allocator);
    replay.assigned_at_ms = 500;

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, replay);
    defer testing.allocator.free(hash_b);

    try testing.expectEqualStrings(hash_a, hash_b);
}

test "RuntimeLease content hash ignores assigned_at changes without optional fields" {
    const testing = std.testing;

    var lease_a = RuntimeLease{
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
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    lease_b.assigned_at_ms = 101;

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);

    try testing.expectEqualStrings(hash_a, hash_b);
}

test "RuntimeLease content hash changes when expires_at changes" {
    const testing = std.testing;

    var lease_a = RuntimeLease{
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
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    lease_b.expires_at_ms = 201;

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);

    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));
}

test "RuntimeLease content hash changes when runtime access override changes" {
    const testing = std.testing;

    var lease_a = RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .runtime_access_override_json = try testing.allocator.dupe(u8, "{\"autonomy_level\":\"read_only\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    testing.allocator.free(lease_b.runtime_access_override_json.?);
    lease_b.runtime_access_override_json = try testing.allocator.dupe(u8, "{\"autonomy_level\":\"full\"}");

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);

    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));
}

test "RuntimeLease content hash ignores runtime access override json formatting" {
    const testing = std.testing;

    var lease_a = RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
        .sts = null,
        .runtime_access_override_json = try testing.allocator.dupe(
            u8,
            "{ \"workspace_only\": true, \"autonomy_level\": \"read_only\" }",
        ),
        .assigned_at_ms = 100,
        .expires_at_ms = 200,
        .content_hash = &.{},
    };
    defer lease_a.deinit(testing.allocator);

    var lease_b = try lease_a.clone(testing.allocator);
    defer lease_b.deinit(testing.allocator);
    testing.allocator.free(lease_b.runtime_access_override_json.?);
    lease_b.runtime_access_override_json = try testing.allocator.dupe(
        u8,
        "{\"autonomy_level\":\"read_only\",\"workspace_only\":true}",
    );

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);

    try testing.expectEqualStrings(hash_a, hash_b);
}

test "RuntimeLease clone releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, cloneFailureImpl, .{});
}

test "RuntimeLease fromRecord releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, fromRecordFailureImpl, .{});
}
