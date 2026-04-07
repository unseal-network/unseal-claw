const std = @import("std");
const lease_mod = @import("lease.zig");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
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
        return;
    }
    hasher.update(&[_]u8{0});
}

fn eqlOptionalBytes(left: ?[]const u8, right: ?[]const u8) bool {
    if (left) |left_bytes| {
        if (right) |right_bytes| return std.mem.eql(u8, left_bytes, right_bytes);
        return false;
    }
    return right == null;
}

fn validateNonEmpty(bytes: []const u8) !void {
    if (bytes.len == 0) return error.InvalidRuntimeSpec;
}

fn validateOptionalNonEmpty(bytes: ?[]const u8) !void {
    if (bytes) |slice| {
        if (slice.len == 0) return error.InvalidRuntimeSpec;
    }
}

fn emptyRuntimeSpec() RuntimeSpec {
    return .{
        .provider = &.{},
        .model = &.{},
        .api_key = &.{},
        .base_url = null,
        .soul = null,
    };
}

pub const RuntimeSpec = struct {
    provider: []u8,
    model: []u8,
    api_key: []u8,
    base_url: ?[]u8,
    soul: ?[]u8,

    pub fn deinit(self: *RuntimeSpec, allocator: std.mem.Allocator) void {
        allocator.free(self.provider);
        allocator.free(self.model);
        allocator.free(self.api_key);
        freeOptional(allocator, self.base_url);
        freeOptional(allocator, self.soul);
        self.* = undefined;
    }

    pub fn validate(self: RuntimeSpec) !void {
        try validateNonEmpty(self.provider);
        try validateNonEmpty(self.model);
        try validateNonEmpty(self.api_key);
        try validateOptionalNonEmpty(self.base_url);
        try validateOptionalNonEmpty(self.soul);
    }

    pub fn fromLease(allocator: std.mem.Allocator, lease: lease_mod.RuntimeLease) !RuntimeSpec {
        var spec = emptyRuntimeSpec();
        errdefer spec.deinit(allocator);

        spec.provider = try allocator.dupe(u8, lease.provider);
        spec.model = try allocator.dupe(u8, lease.model);
        spec.api_key = try allocator.dupe(u8, lease.api_key);
        spec.base_url = try dupeOptional(allocator, lease.base_url);
        spec.soul = try dupeOptional(allocator, lease.soul);
        try spec.validate();
        return spec;
    }

    pub fn clone(self: RuntimeSpec, allocator: std.mem.Allocator) !RuntimeSpec {
        var spec = emptyRuntimeSpec();
        errdefer spec.deinit(allocator);

        spec.provider = try allocator.dupe(u8, self.provider);
        spec.model = try allocator.dupe(u8, self.model);
        spec.api_key = try allocator.dupe(u8, self.api_key);
        spec.base_url = try dupeOptional(allocator, self.base_url);
        spec.soul = try dupeOptional(allocator, self.soul);
        try spec.validate();
        return spec;
    }

    pub fn computeIdentityHash(self: RuntimeSpec, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("unseal.runtime.spec.v2");
        updateBytes(&hasher, self.provider);
        updateBytes(&hasher, self.model);
        updateBytes(&hasher, self.api_key);
        updateOptionalBytes(&hasher, self.base_url);
        updateOptionalBytes(&hasher, self.soul);

        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        hasher.final(&digest);
        const hex = std.fmt.bytesToHex(digest, .lower);
        return allocator.dupe(u8, hex[0..]);
    }

    pub fn eql(self: RuntimeSpec, other: RuntimeSpec) bool {
        return std.mem.eql(u8, self.provider, other.provider) and
            std.mem.eql(u8, self.model, other.model) and
            std.mem.eql(u8, self.api_key, other.api_key) and
            eqlOptionalBytes(self.base_url, other.base_url) and
            eqlOptionalBytes(self.soul, other.soul);
    }
};

fn makeLease(
    allocator: std.mem.Allocator,
    soul: []const u8,
    sts: []const u8,
    assigned_at_ms: i64,
    expires_at_ms: i64,
) !lease_mod.RuntimeLease {
    return .{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "device-a"),
        .agent_id = try allocator.dupe(u8, "agent-a"),
        .provider = try allocator.dupe(u8, "openai"),
        .model = try allocator.dupe(u8, "gpt-4.1"),
        .api_key = try allocator.dupe(u8, "test-key"),
        .base_url = try allocator.dupe(u8, "https://api.example.com"),
        .soul = try allocator.dupe(u8, soul),
        .sts = try allocator.dupe(u8, sts),
        .assigned_at_ms = assigned_at_ms,
        .expires_at_ms = expires_at_ms,
        .content_hash = try allocator.dupe(u8, "placeholder"),
    };
}

fn fromLeaseFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    var lease = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease.deinit(testing.allocator);

    var spec = try RuntimeSpec.fromLease(allocator, lease);
    defer spec.deinit(allocator);
}

fn cloneFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    var lease = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease.deinit(testing.allocator);

    var spec = try RuntimeSpec.fromLease(testing.allocator, lease);
    defer spec.deinit(testing.allocator);

    var cloned = try spec.clone(allocator);
    defer cloned.deinit(allocator);
}

test "RuntimeSpec identity ignores sts and lease timing" {
    const testing = std.testing;

    var lease_a = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"two\"}", 300, 400);
    defer lease_b.deinit(testing.allocator);

    var spec_a = try RuntimeSpec.fromLease(testing.allocator, lease_a);
    defer spec_a.deinit(testing.allocator);
    var spec_b = try RuntimeSpec.fromLease(testing.allocator, lease_b);
    defer spec_b.deinit(testing.allocator);

    const hash_a = try spec_a.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_a);
    const hash_b = try spec_b.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_b);

    try testing.expectEqualStrings(hash_a, hash_b);
}

test "RuntimeSpec identity changes on behavior fields" {
    const testing = std.testing;

    var lease_a = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "stern", "{\"bucket\":\"one\"}", 100, 200);
    defer lease_b.deinit(testing.allocator);

    var spec_a = try RuntimeSpec.fromLease(testing.allocator, lease_a);
    defer spec_a.deinit(testing.allocator);
    var spec_b = try RuntimeSpec.fromLease(testing.allocator, lease_b);
    defer spec_b.deinit(testing.allocator);

    const hash_a = try spec_a.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_a);
    const hash_b = try spec_b.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_b);

    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));
}

test "RuntimeSpec identity ignores agent id changes when behavior matches" {
    const testing = std.testing;

    var lease_a = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "helpful", "{\"bucket\":\"one\"}", 100, 200);
    defer lease_b.deinit(testing.allocator);

    testing.allocator.free(lease_b.agent_id);
    lease_b.agent_id = try testing.allocator.dupe(u8, "agent-b");

    var spec_a = try RuntimeSpec.fromLease(testing.allocator, lease_a);
    defer spec_a.deinit(testing.allocator);
    var spec_b = try RuntimeSpec.fromLease(testing.allocator, lease_b);
    defer spec_b.deinit(testing.allocator);

    const hash_a = try spec_a.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_a);
    const hash_b = try spec_b.computeIdentityHash(testing.allocator);
    defer testing.allocator.free(hash_b);

    try testing.expectEqualStrings(hash_a, hash_b);
    try testing.expect(spec_a.eql(spec_b));
}

test "RuntimeSpec validate rejects empty optional fields while null remains valid" {
    const testing = std.testing;

    var valid_null_optional = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
    };
    defer valid_null_optional.deinit(testing.allocator);
    try valid_null_optional.validate();

    var invalid_empty_optional = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, ""),
        .soul = null,
    };
    defer invalid_empty_optional.deinit(testing.allocator);

    try testing.expectError(error.InvalidRuntimeSpec, invalid_empty_optional.validate());
    try testing.expectError(
        error.InvalidRuntimeSpec,
        invalid_empty_optional.computeIdentityHash(testing.allocator),
    );
}

test "RuntimeSpec validate rejects empty required and optional fields" {
    const testing = std.testing;

    var invalid_provider = RuntimeSpec{
        .provider = &.{},
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
    };
    defer invalid_provider.deinit(testing.allocator);
    try testing.expectError(error.InvalidRuntimeSpec, invalid_provider.validate());

    var invalid_model = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = &.{},
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
    };
    defer invalid_model.deinit(testing.allocator);
    try testing.expectError(error.InvalidRuntimeSpec, invalid_model.validate());

    var invalid_api_key = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = &.{},
        .base_url = null,
        .soul = null,
    };
    defer invalid_api_key.deinit(testing.allocator);
    try testing.expectError(error.InvalidRuntimeSpec, invalid_api_key.validate());

    var invalid_base_url = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, ""),
        .soul = null,
    };
    defer invalid_base_url.deinit(testing.allocator);
    try testing.expectError(error.InvalidRuntimeSpec, invalid_base_url.validate());

    var invalid_soul = RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, ""),
    };
    defer invalid_soul.deinit(testing.allocator);
    try testing.expectError(error.InvalidRuntimeSpec, invalid_soul.validate());
}

test "RuntimeSpec fromLease releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, fromLeaseFailureImpl, .{});
}

test "RuntimeSpec clone releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, cloneFailureImpl, .{});
}
