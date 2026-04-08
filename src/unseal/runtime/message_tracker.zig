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

    pub fn lookup(self: *const MessageTracker, agent_id: []const u8, message_id: []const u8) ?ReplayEntry {
        var stack_buf: [512]u8 = undefined;
        const key = std.fmt.bufPrint(&stack_buf, "{s}\x00{s}", .{ agent_id, message_id }) catch return null;
        const entry = self.entries.get(key) orelse return null;
        return .{
            .state = entry.state,
            .message_json = entry.message_json,
        };
    }

    pub fn recordAccepted(self: *MessageTracker, agent_id: []const u8, message_id: []const u8) !void {
        const key = try makeKey(self.allocator, agent_id, message_id);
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

    pub fn recordAcceptedReply(self: *MessageTracker, agent_id: []const u8, message_id: []const u8, message_json: []const u8) !void {
        const key = try makeKey(self.allocator, agent_id, message_id);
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

    pub fn recordTerminalReply(self: *MessageTracker, agent_id: []const u8, message_id: []const u8, message_json: []const u8) !void {
        const key = try makeKey(self.allocator, agent_id, message_id);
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
};

test "MessageTracker replays same terminal reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAccepted("@agent:hs", "req-1");
    try tracker.recordTerminalReply("@agent:hs", "req-1", "{\"msgtype\":\"tool.result\"}");

    const replay = tracker.lookup("@agent:hs", "req-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"tool.result\"}", replay.message_json.?);
}

test "MessageTracker replays accepted reply for duplicate request id" {
    const testing = std.testing;
    var tracker = MessageTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAcceptedReply("@agent:hs", "req-2", "{\"msgtype\":\"task.accepted\"}");

    const replay = tracker.lookup("@agent:hs", "req-2") orelse return error.MissingReplay;
    try testing.expectEqual(.accepted, replay.state);
    try testing.expectEqualStrings("{\"msgtype\":\"task.accepted\"}", replay.message_json.?);
}
