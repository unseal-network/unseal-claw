//! ProviderConfigQueue — thread-safe queue of dynamic LLM provider credentials.
//!
//! The cloud agent sends `context.assign` to-device events that inject
//! temporary API credentials (provider name, api_key, model, expiry).
//! This queue holds those entries and supports expiry sweeping.

const std = @import("std");

pub const ProviderEntry = struct {
    api_key: []u8,
    provider: []u8,
    model: []u8,
    base_url: ?[]u8,
    soul: ?[]u8,
    expires_at: i64,

    pub fn deinit(self: ProviderEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.api_key);
        allocator.free(self.provider);
        allocator.free(self.model);
        if (self.base_url) |u| allocator.free(u);
        if (self.soul) |s| allocator.free(s);
    }
};

pub const ProviderEntryInput = struct {
    api_key: []const u8,
    provider: []const u8,
    model: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
    expires_at: i64,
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
        const base_url: ?[]u8 = if (input.base_url) |u| blk: {
            const duped = try self.allocator.dupe(u8, u);
            break :blk duped;
        } else null;
        errdefer if (base_url) |u| self.allocator.free(u);
        const soul: ?[]u8 = if (input.soul) |s| blk: {
            const duped = try self.allocator.dupe(u8, s);
            break :blk duped;
        } else null;
        errdefer if (soul) |s| self.allocator.free(s);

        const entry = ProviderEntry{
            .api_key = api_key,
            .provider = provider,
            .model = model,
            .base_url = base_url,
            .soul = soul,
            .expires_at = input.expires_at,
        };

        self.mu.lock();
        defer self.mu.unlock();
        try self.entries.append(self.allocator, entry);
    }

    pub fn peek(self: *ProviderConfigQueue) ?ProviderEntryView {
        self.mu.lock();
        defer self.mu.unlock();
        const now = std.time.timestamp();
        var i = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = &self.entries.items[i];
            if (e.expires_at > now) {
                return ProviderEntryView{
                    .api_key = e.api_key,
                    .provider = e.provider,
                    .model = e.model,
                    .base_url = e.base_url,
                    .soul = e.soul,
                    .expires_at = e.expires_at,
                };
            }
        }
        return null;
    }

    pub fn sweepExpired(self: *ProviderConfigQueue) void {
        self.mu.lock();
        defer self.mu.unlock();
        const now = std.time.timestamp();
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (self.entries.items[i].expires_at <= now) {
                self.entries.items[i].deinit(self.allocator);
                _ = self.entries.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }
};

pub const ProviderEntryView = struct {
    api_key: []const u8,
    provider: []const u8,
    model: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
    expires_at: i64,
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
        .expires_at = std.time.timestamp() + 3600,
    });

    const view = q.peek();
    try std.testing.expect(view != null);
    try std.testing.expectEqualStrings("sk-1", view.?.api_key);
    try std.testing.expectEqualStrings("anthropic", view.?.provider);
    try std.testing.expectEqualStrings("claude-opus-4-5", view.?.model);
    try std.testing.expect(view.?.base_url == null);
    try std.testing.expect(view.?.soul == null);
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
        .expires_at = std.time.timestamp() + 3600,
    });
    try q.push(.{
        .api_key = "sk-new",
        .provider = "anthropic",
        .model = "claude-opus-4-5",
        .base_url = null,
        .soul = null,
        .expires_at = std.time.timestamp() + 7200,
    });

    const view = q.peek();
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
        .expires_at = std.time.timestamp() - 1,
    });

    q.sweepExpired();
    try std.testing.expect(q.peek() == null);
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
        .expires_at = std.time.timestamp() + 3600,
    });

    q.sweepExpired();
    const view = q.peek();
    try std.testing.expect(view != null);
    try std.testing.expectEqualStrings("valid", view.?.api_key);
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
        .expires_at = std.time.timestamp() + 3600,
    });

    const view = q.peek();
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
        .expires_at = std.time.timestamp() + 3600,
    });

    const view = q.peek();
    try std.testing.expect(view != null);
    try std.testing.expect(view.?.base_url != null);
    try std.testing.expectEqualStrings("https://proxy.example.com/v1", view.?.base_url.?);
}

test "ProviderConfigQueue: empty queue peek returns null" {
    var q = ProviderConfigQueue.init(std.testing.allocator);
    defer q.deinit();
    try std.testing.expect(q.peek() == null);
}
