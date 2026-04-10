const std = @import("std");

fn hashPayload(allocator: std.mem.Allocator, payload_json: []const u8) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(payload_json, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
}

pub const ReplayState = enum {
    accepted,
    terminal_reply,
};

pub const ReplayEntry = struct {
    state: ReplayState,
    payload_hash: []u8,
    message_json: ?[]u8,
};

pub const ReplayResolution = union(enum) {
    missing,
    replay: ReplayEntry,
    conflict: PayloadConflict,
};

pub const PayloadConflict = struct {
    stored_payload_hash: []const u8,
};

pub const MessageTracker = struct {
    allocator: std.mem.Allocator,
    entries: std.StringHashMapUnmanaged(ReplayEntry) = .empty,

    pub fn init(allocator: std.mem.Allocator) MessageTracker {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *MessageTracker) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.payload_hash);
            if (entry.value_ptr.message_json) |value| self.allocator.free(value);
        }
        self.entries.deinit(self.allocator);
    }

    fn makeKey(allocator: std.mem.Allocator, agent_id: []const u8, message_id: []const u8) ![]u8 {
        return std.fmt.allocPrint(allocator, "{s}\x00{s}", .{ agent_id, message_id });
    }

    fn makeScopedKey(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
    ) ![]u8 {
        return std.fmt.allocPrint(
            allocator,
            "{s}\x00{s}\x00{s}\x00{s}",
            .{ sender_user_id, sender_device_id, agent_id, message_id },
        );
    }

    pub fn lookup(
        self: *const MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
    ) ?ReplayEntry {
        const key = makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id) catch return null;
        defer self.allocator.free(key);
        const entry = self.entries.get(key) orelse return null;
        return .{
            .state = entry.state,
            .payload_hash = entry.payload_hash,
            .message_json = entry.message_json,
        };
    }

    pub fn resolve(
        self: *const MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        payload_json: []const u8,
    ) !ReplayResolution {
        const entry = self.lookup(sender_user_id, sender_device_id, agent_id, message_id) orelse return .missing;
        const incoming_payload_hash = try hashPayload(self.allocator, payload_json);
        defer self.allocator.free(incoming_payload_hash);

        if (std.mem.eql(u8, entry.payload_hash, incoming_payload_hash)) {
            return .{ .replay = entry };
        }
        return .{
            .conflict = .{
                .stored_payload_hash = entry.payload_hash,
            },
        };
    }

    pub fn recordAccepted(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        payload_json: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);
        const payload_hash = try hashPayload(self.allocator, payload_json);
        errdefer self.allocator.free(payload_hash);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.state == .terminal_reply) {
                self.allocator.free(payload_hash);
                return;
            }
            self.allocator.free(gop.value_ptr.payload_hash);
            gop.value_ptr.* = .{ .state = .accepted, .payload_hash = payload_hash, .message_json = null };
            return;
        }
        gop.value_ptr.* = .{ .state = .accepted, .payload_hash = payload_hash, .message_json = null };
    }

    pub fn recordAcceptedReply(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        payload_json: []const u8,
        message_json: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);
        const payload_hash = try hashPayload(self.allocator, payload_json);
        errdefer self.allocator.free(payload_hash);
        const owned_message = try self.allocator.dupe(u8, message_json);
        errdefer self.allocator.free(owned_message);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.state == .terminal_reply) {
                self.allocator.free(payload_hash);
                self.allocator.free(owned_message);
                return;
            }
            self.allocator.free(gop.value_ptr.payload_hash);
            if (gop.value_ptr.message_json) |value| self.allocator.free(value);
            gop.value_ptr.* = .{
                .state = .accepted,
                .payload_hash = payload_hash,
                .message_json = owned_message,
            };
            return;
        }
        gop.value_ptr.* = .{
            .state = .accepted,
            .payload_hash = payload_hash,
            .message_json = owned_message,
        };
    }

    pub fn recordTerminalReply(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        payload_json: []const u8,
        message_json: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);
        const payload_hash = try hashPayload(self.allocator, payload_json);
        errdefer self.allocator.free(payload_hash);
        const owned_message = try self.allocator.dupe(u8, message_json);
        errdefer self.allocator.free(owned_message);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            self.allocator.free(gop.value_ptr.payload_hash);
            if (gop.value_ptr.message_json) |value| self.allocator.free(value);
            gop.value_ptr.* = .{
                .state = .terminal_reply,
                .payload_hash = payload_hash,
                .message_json = owned_message,
            };
            return;
        }
        gop.value_ptr.* = .{
            .state = .terminal_reply,
            .payload_hash = payload_hash,
            .message_json = owned_message,
        };
    }

    pub fn clearAccepted(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
    ) void {
        const key = makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id) catch return;
        defer self.allocator.free(key);

        const removed = self.entries.fetchRemove(key) orelse return;
        if (removed.value.state == .terminal_reply) {
            const restored_key = self.allocator.dupe(u8, removed.key) catch {
                self.allocator.free(removed.value.payload_hash);
                if (removed.value.message_json) |value| self.allocator.free(value);
                self.allocator.free(removed.key);
                return;
            };
            self.entries.put(self.allocator, restored_key, removed.value) catch {
                self.allocator.free(restored_key);
                self.allocator.free(removed.value.payload_hash);
                if (removed.value.message_json) |value| self.allocator.free(value);
            };
            self.allocator.free(removed.key);
            return;
        }

        self.allocator.free(removed.key);
        self.allocator.free(removed.value.payload_hash);
        if (removed.value.message_json) |value| self.allocator.free(value);
    }
};

test "MessageTracker replays same terminal reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAccepted("@sender:hs", "DEV1", "@agent:hs", "req-1", "{\"id\":\"req-1\"}");
    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-1", "{\"id\":\"req-1\"}", "{\"msgtype\":\"tool.result\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"tool.result\"}", replay.message_json.?);
}

test "MessageTracker replays accepted reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-2", "{\"id\":\"req-2\"}", "{\"msgtype\":\"task.accepted\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-2") orelse return error.MissingReplay;
    try testing.expectEqual(.accepted, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"task.accepted\"}", replay.message_json.?);
}

test "MessageTracker detects duplicate request id payload conflicts within sender scope" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    const original_payload_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-3","agent_id":"@agent:hs","content":{"task_id":"task-1","prompt":"alpha"}}
    ;
    const conflicting_payload_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-3","agent_id":"@agent:hs","content":{"task_id":"task-1","prompt":"beta"}}
    ;
    const conflicting_payload_hash = try hashPayload(testing.allocator, conflicting_payload_json);
    defer testing.allocator.free(conflicting_payload_hash);
    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-3", original_payload_json, "{\"msgtype\":\"task.accepted\"}");

    const resolution = try tracker.resolve("@sender:hs", "DEV1", "@agent:hs", "req-3", conflicting_payload_json);
    switch (resolution) {
        .conflict => |conflict| {
            try testing.expect(!std.mem.eql(u8, conflict.stored_payload_hash, conflicting_payload_hash));
        },
        else => return error.ExpectedIdempotencyConflict,
    }
}

test "MessageTracker replays duplicate request id with matching payload within sender scope" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    const payload_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-4","agent_id":"@agent:hs","content":{"task_id":"task-1","prompt":"alpha"}}
    ;
    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-4", payload_json, "{\"msgtype\":\"task.result\"}");

    const resolution = try tracker.resolve("@sender:hs", "DEV1", "@agent:hs", "req-4", payload_json);
    switch (resolution) {
        .replay => |entry| {
            try testing.expectEqual(.terminal_reply, entry.state);
            try testing.expectEqualStrings("{\"msgtype\":\"task.result\"}", entry.message_json.?);
        },
        else => return error.ExpectedIdempotencyReplay,
    }
}

test "MessageTracker looks up long agent and message ids without truncation" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    const long_agent_id = try std.mem.concat(testing.allocator, u8, &[_][]const u8{
        "@",
        "agent-" ** 80,
        ":example.com",
    });
    defer testing.allocator.free(long_agent_id);
    const long_message_id = try std.mem.concat(testing.allocator, u8, &[_][]const u8{
        "msg-",
        "request-" ** 80,
    });
    defer testing.allocator.free(long_message_id);

    try tracker.recordTerminalReply("@sender:hs", "DEV1", long_agent_id, long_message_id, "{\"id\":\"req-long\"}", "{\"msgtype\":\"tool.result\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", long_agent_id, long_message_id) orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"tool.result\"}", replay.message_json.?);
}

test "MessageTracker clears accepted replay without removing terminal reply" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-accepted", "{\"id\":\"req-accepted\"}", "{\"msgtype\":\"task.accepted\"}");
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-accepted");
    try testing.expect(tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-accepted") == null);

    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-terminal", "{\"id\":\"req-terminal\"}", "{\"msgtype\":\"task.result\"}");
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-terminal");
    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-terminal") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"task.result\"}", replay.message_json.?);
}

test "MessageTracker isolates replay state across sender contexts" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordTerminalReply("@sender-a:hs", "DEV-A", "@agent:hs", "req-1", "{\"id\":\"req-1\"}", "{\"msgtype\":\"tool.result\"}");

    try testing.expect(tracker.lookup("@sender-b:hs", "DEV-B", "@agent:hs", "req-1") == null);
    const replay = tracker.lookup("@sender-a:hs", "DEV-A", "@agent:hs", "req-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
}
