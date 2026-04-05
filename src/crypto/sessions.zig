//! SessionCache — per-sender Olm session store.
//!
//! Maps a sender key (Curve25519 identity key string) to an established
//! OlmSession.  On first message from a sender the inbound session is
//! created from the pre-key message and cached.  Subsequent messages from
//! the same sender reuse the existing session.
//!
//! Thread-safety: NOT thread-safe.  The caller (runUnsealLoop) must access
//! this from a single thread.

const std = @import("std");
const olm = @import("olm.zig");

pub const SessionCacheError = error{
    SenderKeyNotFound,
    DecryptFailed,
};

/// A single cached entry: sender_key → OlmSession (owned).
const Entry = struct {
    sender_key: []u8, // owned
    session: olm.OlmSession,
};

pub const SessionCache = struct {
    allocator: std.mem.Allocator,
    entries: std.array_list.Managed(Entry),

    pub fn init(allocator: std.mem.Allocator) SessionCache {
        return .{
            .allocator = allocator,
            .entries = std.array_list.Managed(Entry).init(allocator),
        };
    }

    pub fn deinit(self: *SessionCache) void {
        for (self.entries.items) |entry| {
            self.allocator.free(entry.sender_key);
            entry.session.deinit(self.allocator);
        }
        self.entries.deinit();
    }

    /// Store a session for the given sender key.  If a session for this
    /// sender key already exists it is replaced (old session freed).
    pub fn put(self: *SessionCache, sender_key: []const u8, session: olm.OlmSession) !void {
        // Check for existing entry to replace.
        for (self.entries.items, 0..) |*entry, i| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) {
                // Free the old session.
                entry.session.deinit(self.allocator);
                entry.session = session;
                _ = i;
                return;
            }
        }
        // New entry.
        const key_copy = try self.allocator.dupe(u8, sender_key);
        errdefer self.allocator.free(key_copy);
        try self.entries.append(Entry{
            .sender_key = key_copy,
            .session = session,
        });
    }

    /// Retrieve the session for a sender key, or null if none.
    pub fn get(self: *SessionCache, sender_key: []const u8) ?*olm.OlmSession {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) {
                return &entry.session;
            }
        }
        return null;
    }

    /// Decrypt a to-device message from `sender_key`.
    ///
    /// - If no session exists yet and message is a pre-key message, creates
    ///   an inbound session from `account`, caches it, then decrypts.
    /// - If a session already exists, decrypts with it.
    /// - Returns owned plaintext slice (caller must free).
    pub fn decryptToDevice(
        self: *SessionCache,
        account: olm.OlmAccount,
        sender_key: []const u8,
        message: olm.CipherMessage,
    ) ![]u8 {
        if (self.get(sender_key)) |session| {
            // Existing session — decrypt directly.
            return session.decrypt(self.allocator, message);
        }

        // No existing session.  Only pre-key messages can establish one.
        if (message.msg_type != .pre_key) {
            return SessionCacheError.SenderKeyNotFound;
        }

        // Create inbound session from the pre-key message.
        const new_session = try olm.OlmSession.initInbound(self.allocator, account, message);
        // Cache it (put takes ownership of session on success).
        try self.put(sender_key, new_session);

        // Now decrypt using the cached session.
        const cached = self.get(sender_key).?;
        return cached.decrypt(self.allocator, message);
    }

    /// Remove and free the session for a sender key.  No-op if not found.
    pub fn remove(self: *SessionCache, sender_key: []const u8) void {
        for (self.entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) {
                self.allocator.free(entry.sender_key);
                entry.session.deinit(self.allocator);
                _ = self.entries.swapRemove(i);
                return;
            }
        }
    }
};

// ---------------------------------------------------------------------------
// Tests (pure logic — no libolm calls, so they run without linking)
// ---------------------------------------------------------------------------

test "SessionCache: init and deinit empty" {
    var cache = SessionCache.init(std.testing.allocator);
    defer cache.deinit();
    try std.testing.expectEqual(@as(usize, 0), cache.entries.items.len);
}

test "SessionCache: get returns null for unknown key" {
    var cache = SessionCache.init(std.testing.allocator);
    defer cache.deinit();
    try std.testing.expect(cache.get("AAAAAAAAAA") == null);
}

test "SessionCache: remove no-ops for unknown key" {
    var cache = SessionCache.init(std.testing.allocator);
    defer cache.deinit();
    cache.remove("unknown_key"); // should not crash
}
