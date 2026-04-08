const std = @import("std");

pub const ReplayState = enum {
    accepted,
    terminal_reply,
};

pub const ReplayEntry = struct {
    state: ReplayState,
    message_json: ?[]u8,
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
            .message_json = entry.message_json,
        };
    }

    pub fn recordAccepted(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.state == .terminal_reply) return;
            gop.value_ptr.* = .{ .state = .accepted, .message_json = null };
            return;
        }
        gop.value_ptr.* = .{ .state = .accepted, .message_json = null };
    }

    pub fn recordAcceptedReply(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        message_json: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);

        const owned_message = try self.allocator.dupe(u8, message_json);
        errdefer self.allocator.free(owned_message);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.state == .terminal_reply) {
                self.allocator.free(owned_message);
                return;
            }
            if (gop.value_ptr.message_json) |value| self.allocator.free(value);
            gop.value_ptr.* = .{
                .state = .accepted,
                .message_json = owned_message,
            };
            return;
        }
        gop.value_ptr.* = .{
            .state = .accepted,
            .message_json = owned_message,
        };
    }

    pub fn recordTerminalReply(
        self: *MessageTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        message_json: []const u8,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);

        const owned_message = try self.allocator.dupe(u8, message_json);
        errdefer self.allocator.free(owned_message);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.message_json) |value| self.allocator.free(value);
            gop.value_ptr.* = .{
                .state = .terminal_reply,
                .message_json = owned_message,
            };
            return;
        }
        gop.value_ptr.* = .{
            .state = .terminal_reply,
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
                if (removed.value.message_json) |value| self.allocator.free(value);
                self.allocator.free(removed.key);
                return;
            };
            self.entries.put(self.allocator, restored_key, removed.value) catch {
                self.allocator.free(restored_key);
                if (removed.value.message_json) |value| self.allocator.free(value);
            };
            self.allocator.free(removed.key);
            return;
        }

        self.allocator.free(removed.key);
        if (removed.value.message_json) |value| self.allocator.free(value);
    }
};

test "MessageTracker replays same terminal reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAccepted("@sender:hs", "DEV1", "@agent:hs", "req-1");
    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-1", "{\"msgtype\":\"tool.result\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"tool.result\"}", replay.message_json.?);
}

test "MessageTracker replays accepted reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-2", "{\"msgtype\":\"task.accepted\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-2") orelse return error.MissingReplay;
    try testing.expectEqual(.accepted, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"task.accepted\"}", replay.message_json.?);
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

    try tracker.recordTerminalReply("@sender:hs", "DEV1", long_agent_id, long_message_id, "{\"msgtype\":\"tool.result\"}");

    const replay = tracker.lookup("@sender:hs", "DEV1", long_agent_id, long_message_id) orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"tool.result\"}", replay.message_json.?);
}

test "MessageTracker clears accepted replay without removing terminal reply" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-accepted", "{\"msgtype\":\"task.accepted\"}");
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-accepted");
    try testing.expect(tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-accepted") == null);

    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-terminal", "{\"msgtype\":\"task.result\"}");
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-terminal");
    const replay = tracker.lookup("@sender:hs", "DEV1", "@agent:hs", "req-terminal") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"task.result\"}", replay.message_json.?);
}

test "MessageTracker isolates replay state across sender contexts" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordTerminalReply("@sender-a:hs", "DEV-A", "@agent:hs", "req-1", "{\"msgtype\":\"tool.result\"}");

    try testing.expect(tracker.lookup("@sender-b:hs", "DEV-B", "@agent:hs", "req-1") == null);
    const replay = tracker.lookup("@sender-a:hs", "DEV-A", "@agent:hs", "req-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
}
