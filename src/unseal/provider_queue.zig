//! ProviderConfigQueue — thread-safe queue of dynamic LLM provider credentials.
//!
//! The cloud agent sends `context.assign` to-device events that inject
//! temporary API credentials (provider name, api_key, model, expiry).
//! This queue holds those entries and supports expiry sweeping.

const std = @import("std");
const std_compat = @import("compat");

pub const ProviderEntry = struct {
    api_key: []u8,
    provider: []u8,
    model: []u8,
    base_url: ?[]u8,
    soul: ?[]u8,
    expires_at_ms: i64,

    pub fn deinit(self: ProviderEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.api_key);
        allocator.free(self.provider);
        allocator.free(self.model);
        if (self.base_url) |u| allocator.free(u);
        if (self.soul) |s| allocator.free(s);
    }

    pub fn clone(self: ProviderEntry, allocator: std.mem.Allocator) !ProviderEntry {
        const api_key = try allocator.dupe(u8, self.api_key);
        errdefer allocator.free(api_key);
        const provider = try allocator.dupe(u8, self.provider);
        errdefer allocator.free(provider);
        const model = try allocator.dupe(u8, self.model);
        errdefer allocator.free(model);
        const base_url: ?[]u8 = if (self.base_url) |value| blk: {
            const duped = try allocator.dupe(u8, value);
            break :blk duped;
        } else null;
        errdefer if (base_url) |value| allocator.free(value);
        const soul: ?[]u8 = if (self.soul) |value| blk: {
            const duped = try allocator.dupe(u8, value);
            break :blk duped;
        } else null;
        errdefer if (soul) |value| allocator.free(value);

        return .{
            .api_key = api_key,
            .provider = provider,
            .model = model,
            .base_url = base_url,
            .soul = soul,
            .expires_at_ms = self.expires_at_ms,
        };
    }
};

pub const ProviderEntryInput = struct {
    api_key: []const u8,
    provider: []const u8,
    model: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
    expires_at_ms: i64,
};

pub const ProviderConfigQueue = struct {
    mu: std.Thread.Mutex = .{},
    entries: std.ArrayListUnmanaged(ProviderEntry) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) ProviderConfigQueue {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ProviderConfigQueue) void {
        self.mu.lock();
        defer self.mu.unlock();
        for (self.entries.items) |entry| entry.deinit(self.allocator);
        self.entries.deinit(self.allocator);
    }

    pub fn push(self: *ProviderConfigQueue, input: ProviderEntryInput) !void {
        const api_key = try self.allocator.dupe(u8, input.api_key);
        errdefer self.allocator.free(api_key);
        const provider = try self.allocator.dupe(u8, input.provider);
        errdefer self.allocator.free(provider);
        const model = try self.allocator.dupe(u8, input.model);
        errdefer self.allocator.free(model);
        const base_url: ?[]u8 = if (input.base_url) |u|
            try self.allocator.dupe(u8, u)
        else
            null;
        errdefer if (base_url) |value| self.allocator.free(value);
        const soul: ?[]u8 = if (input.soul) |s|
            try self.allocator.dupe(u8, s)
        else
            null;
        errdefer if (soul) |value| self.allocator.free(value);

        const entry = ProviderEntry{
            .api_key = api_key,
            .provider = provider,
            .model = model,
            .base_url = base_url,
            .soul = soul,
            .expires_at_ms = input.expires_at_ms,
        };

        self.mu.lock();
        defer self.mu.unlock();
        try self.entries.append(self.allocator, entry);
    }

    pub fn peekOwned(self: *ProviderConfigQueue, allocator: std.mem.Allocator) !?ProviderEntry {
        self.mu.lock();
        defer self.mu.unlock();
        const now = std_compat.time.milliTimestamp();
        var i = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = &self.entries.items[i];
            if (e.expires_at_ms > now) {
                return try e.clone(allocator);
            }
        }
        return null;
    }

    pub fn sweepExpired(self: *ProviderConfigQueue) void {
        self.mu.lock();
        defer self.mu.unlock();
        const now = std_compat.time.milliTimestamp();
        var read_index: usize = 0;
        var write_index: usize = 0;
        while (read_index < self.entries.items.len) : (read_index += 1) {
            const entry = self.entries.items[read_index];
            if (entry.expires_at_ms <= now) {
                self.entries.items[read_index].deinit(self.allocator);
                continue;
            }
            if (write_index != read_index) {
                self.entries.items[write_index] = entry;
            }
            write_index += 1;
        }
        self.entries.items.len = write_index;
    }
};

test "ProviderConfigQueue: push and peek round-trip" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "sk-1",
        .provider = "anthropic",
        .model = "claude-opus-4-5",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 3_600_000,
    });

    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view != null);
    try std.testing.expectEqualStrings("sk-1", view.?.api_key);
    try std.testing.expectEqualStrings("anthropic", view.?.provider);
    try std.testing.expectEqualStrings("claude-opus-4-5", view.?.model);
    try std.testing.expect(view.?.base_url == null);
    try std.testing.expect(view.?.soul == null);
    try std.testing.expect(view.?.expires_at_ms > std_compat.time.milliTimestamp());
}

test "ProviderConfigQueue: peek returns most recent entry" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "sk-old",
        .provider = "openai",
        .model = "gpt-4",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
    });
    try q.push(.{
        .api_key = "sk-new",
        .provider = "anthropic",
        .model = "claude-opus-4-5",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 120_000,
    });

    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view != null);
    try std.testing.expectEqualStrings("sk-new", view.?.api_key);
}

test "ProviderConfigQueue: sweepExpired removes stale entries" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "old",
        .provider = "openai",
        .model = "gpt-4",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() - 1,
    });

    q.sweepExpired();
    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view == null);
}

test "ProviderConfigQueue: sweepExpired keeps valid entries" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "valid",
        .provider = "openai",
        .model = "gpt-4",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 3_600_000,
    });

    q.sweepExpired();
    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view != null);
    try std.testing.expectEqualStrings("valid", view.?.api_key);
}

test "ProviderConfigQueue: peekOwned snapshot survives queue deinit" {
    var q = ProviderConfigQueue.init(std.testing.allocator);

    try q.push(.{
        .api_key = "sk-snapshot",
        .provider = "anthropic",
        .model = "claude-3",
        .base_url = "https://api.example.com",
        .soul = "assistant",
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
    });

    const view = try q.peekOwned(std.testing.allocator);
    try std.testing.expect(view != null);
    const snapshot = view.?;
    defer snapshot.deinit(std.testing.allocator);
    q.deinit();

    try std.testing.expectEqualStrings("sk-snapshot", snapshot.api_key);
    try std.testing.expectEqualStrings("anthropic", snapshot.provider);
    try std.testing.expectEqualStrings("claude-3", snapshot.model);
    try std.testing.expectEqualStrings("https://api.example.com", snapshot.base_url.?);
    try std.testing.expectEqualStrings("assistant", snapshot.soul.?);
}

test "ProviderConfigQueue: soul field round-trips" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "sk-x",
        .provider = "anthropic",
        .model = "claude-3",
        .base_url = null,
        .soul = "research-assistant",
        .expires_at_ms = std_compat.time.milliTimestamp() + 3_600_000,
    });

    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view != null);
    try std.testing.expect(view.?.soul != null);
    try std.testing.expectEqualStrings("research-assistant", view.?.soul.?);
}

test "ProviderConfigQueue: base_url field round-trips" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "sk-y",
        .provider = "openai",
        .model = "gpt-4o",
        .base_url = "https://proxy.example.com/v1",
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 3_600_000,
    });

    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view != null);
    try std.testing.expect(view.?.base_url != null);
    try std.testing.expectEqualStrings("https://proxy.example.com/v1", view.?.base_url.?);
}

test "ProviderConfigQueue: empty queue peek returns null" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();
    const view = try q.peekOwned(std.testing.allocator);
    defer if (view) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(view == null);
}

test "ProviderConfigQueue: sweepExpired keeps insertion order of survivors" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{
        .api_key = "old-expired",
        .provider = "openai",
        .model = "gpt-4",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() - 1,
    });
    try q.push(.{
        .api_key = "keep-1",
        .provider = "anthropic",
        .model = "claude-3",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
    });
    try q.push(.{
        .api_key = "keep-2",
        .provider = "openai",
        .model = "gpt-4o",
        .base_url = null,
        .soul = null,
        .expires_at_ms = std_compat.time.milliTimestamp() + 120_000,
    });

    q.sweepExpired();
    const newest = try q.peekOwned(std.testing.allocator);
    defer if (newest) |entry| entry.deinit(std.testing.allocator);
    try std.testing.expect(newest != null);
    try std.testing.expectEqualStrings("keep-2", newest.?.api_key);
}
