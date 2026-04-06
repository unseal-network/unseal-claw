const std = @import("std");
const olm = @import("olm.zig");

pub const SessionCacheError = error{
    SenderKeyNotFound,
    DecryptFailed,
};

pub const SessionEntry = struct {
    sender_key: []u8,
    session_id: []u8,
    session: olm.OlmSession,
    dirty: bool,
};

pub const SessionCache = struct {
    allocator: std.mem.Allocator,
    entries: std.array_list.Managed(SessionEntry),

    pub fn init(allocator: std.mem.Allocator) SessionCache {
        return .{
            .allocator = allocator,
            .entries = std.array_list.Managed(SessionEntry).init(allocator),
        };
    }

    pub fn deinit(self: *SessionCache) void {
        for (self.entries.items) |entry| {
            self.allocator.free(entry.sender_key);
            self.allocator.free(entry.session_id);
            entry.session.deinit(self.allocator);
        }
        self.entries.deinit();
    }

    pub fn put(self: *SessionCache, sender_key: []const u8, session: olm.OlmSession) !void {
        const session_id = try session.getSessionId(self.allocator);
        errdefer self.allocator.free(session_id);
        errdefer session.deinit(self.allocator);
        try self.putOwned(sender_key, session_id, session, true);
    }

    pub fn putRestored(
        self: *SessionCache,
        sender_key: []const u8,
        session_id: []const u8,
        session: olm.OlmSession,
    ) !void {
        const session_id_copy = try self.allocator.dupe(u8, session_id);
        errdefer self.allocator.free(session_id_copy);
        errdefer session.deinit(self.allocator);
        try self.putOwned(sender_key, session_id_copy, session, false);
    }

    fn putOwned(
        self: *SessionCache,
        sender_key: []const u8,
        session_id: []u8,
        session: olm.OlmSession,
        dirty: bool,
    ) !void {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) {
                entry.session.deinit(self.allocator);
                self.allocator.free(entry.session_id);
                entry.session = session;
                entry.session_id = session_id;
                entry.dirty = dirty;
                return;
            }
        }

        const key_copy = try self.allocator.dupe(u8, sender_key);
        errdefer self.allocator.free(key_copy);
        try self.entries.append(.{
            .sender_key = key_copy,
            .session_id = session_id,
            .session = session,
            .dirty = dirty,
        });
    }

    pub fn getEntry(self: *SessionCache, sender_key: []const u8) ?*SessionEntry {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) return entry;
        }
        return null;
    }

    pub fn get(self: *SessionCache, sender_key: []const u8) ?*olm.OlmSession {
        return if (self.getEntry(sender_key)) |entry| &entry.session else null;
    }

    pub fn decryptToDevice(
        self: *SessionCache,
        account: olm.OlmAccount,
        sender_key: []const u8,
        message: olm.CipherMessage,
    ) ![]u8 {
        defer self.allocator.free(message.body);

        if (self.getEntry(sender_key)) |entry| {
            const plaintext = try entry.session.decrypt(self.allocator, message);
            entry.dirty = true;
            return plaintext;
        }

        if (message.msg_type != .pre_key) {
            return SessionCacheError.SenderKeyNotFound;
        }

        const new_session = try olm.OlmSession.initInbound(self.allocator, account, message);
        errdefer new_session.deinit(self.allocator);
        try self.put(sender_key, new_session);

        const cached = self.getEntry(sender_key).?;
        const plaintext = try cached.session.decrypt(self.allocator, message);
        cached.dirty = true;
        return plaintext;
    }

    pub fn remove(self: *SessionCache, sender_key: []const u8) void {
        for (self.entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.sender_key, sender_key)) {
                self.allocator.free(entry.sender_key);
                self.allocator.free(entry.session_id);
                entry.session.deinit(self.allocator);
                _ = self.entries.swapRemove(i);
                return;
            }
        }
    }
};
