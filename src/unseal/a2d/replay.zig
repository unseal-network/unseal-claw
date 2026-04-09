const std = @import("std");
const types = @import("types.zig");

pub const ReplayState = enum {
    accepted,
    terminal_reply,
};

pub const ReplayEntry = struct {
    state: ReplayState,

    // Business-native replay state stays typed; protocol adapters serialize it.
    event: ?types.BusinessEvent,

    pub fn deinit(self: *ReplayEntry, allocator: std.mem.Allocator) void {
        if (self.event) |*value| value.deinit(allocator);
        self.* = undefined;
    }
};

pub const ReplayTracker = struct {
    allocator: std.mem.Allocator,
    entries: std.StringHashMapUnmanaged(ReplayEntry) = .empty,

    pub fn init(allocator: std.mem.Allocator) ReplayTracker {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ReplayTracker) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.entries.deinit(self.allocator);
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
        self: *const ReplayTracker,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
    ) !?ReplayEntry {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        defer self.allocator.free(key);
        const entry = self.entries.get(key) orelse return null;
        return .{
            .state = entry.state,
            .event = if (entry.event) |value| try value.clone(allocator) else null,
        };
    }

    pub fn recordAccepted(
        self: *ReplayTracker,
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
            gop.value_ptr.deinit(self.allocator);
            gop.value_ptr.* = .{ .state = .accepted, .event = null };
            return;
        }
        gop.value_ptr.* = .{ .state = .accepted, .event = null };
    }

    pub fn recordAcceptedReply(
        self: *ReplayTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        event: types.BusinessEvent,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);
        var owned_event = try event.clone(self.allocator);
        errdefer owned_event.deinit(self.allocator);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            if (gop.value_ptr.state == .terminal_reply) {
                owned_event.deinit(self.allocator);
                return;
            }
            gop.value_ptr.deinit(self.allocator);
            gop.value_ptr.* = .{ .state = .accepted, .event = owned_event };
            return;
        }
        gop.value_ptr.* = .{ .state = .accepted, .event = owned_event };
    }

    pub fn recordTerminalReply(
        self: *ReplayTracker,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        message_id: []const u8,
        event: types.BusinessEvent,
    ) !void {
        const key = try makeScopedKey(self.allocator, sender_user_id, sender_device_id, agent_id, message_id);
        errdefer self.allocator.free(key);
        var owned_event = try event.clone(self.allocator);
        errdefer owned_event.deinit(self.allocator);

        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(key);
            gop.value_ptr.deinit(self.allocator);
            gop.value_ptr.* = .{ .state = .terminal_reply, .event = owned_event };
            return;
        }
        gop.value_ptr.* = .{ .state = .terminal_reply, .event = owned_event };
    }

    pub fn clearAccepted(
        self: *ReplayTracker,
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
                var owned_value = removed.value;
                owned_value.deinit(self.allocator);
                self.allocator.free(removed.key);
                return;
            };
            self.entries.put(self.allocator, restored_key, removed.value) catch {
                self.allocator.free(restored_key);
                var owned_value = removed.value;
                owned_value.deinit(self.allocator);
            };
            self.allocator.free(removed.key);
            return;
        }

        self.allocator.free(removed.key);
        var owned_value = removed.value;
        owned_value.deinit(self.allocator);
    }
};

pub const MessageTracker = ReplayTracker;

test "ReplayTracker reuses terminal reply for duplicate request id" {
    const testing = std.testing;

    var tracker = ReplayTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordAccepted("@sender:hs", "DEV1", "@agent:hs", "req-1");
    var event = try types.BusinessEvent.initTaskResult(
        testing.allocator,
        "reply-1",
        "@agent:hs",
        "task-1",
        .completed,
        "done",
        null,
        null,
        null,
    );
    defer event.deinit(testing.allocator);
    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-1", event);

    var replay = (try tracker.lookup(testing.allocator, "@sender:hs", "DEV1", "@agent:hs", "req-1")) orelse return error.MissingReplay;
    defer replay.deinit(testing.allocator);
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expect(replay.event != null);
    try testing.expectEqual(types.EventKind.task_result, std.meta.activeTag(replay.event.?.payload));
}

test "ReplayTracker reuses accepted reply for duplicate request id" {
    const testing = std.testing;

    var tracker = ReplayTracker.init(testing.allocator);
    defer tracker.deinit();

    var meta = types.EventMeta{
        .message_id = try testing.allocator.dupe(u8, "reply-2"),
        .agent_id = try testing.allocator.dupe(u8, "@agent:hs"),
        .lease_id = null,
        .reply_to = null,
        .causation_id = null,
        .ts = 1,
        .attempt = 1,
        .deadline_ms = null,
    };
    defer meta.deinit(testing.allocator);

    var event = types.BusinessEvent{
        .meta = try meta.clone(testing.allocator),
        .payload = .{ .task_accepted = .{ .task_id = try testing.allocator.dupe(u8, "task-2") } },
    };
    defer event.deinit(testing.allocator);
    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-2", event);

    var replay = (try tracker.lookup(testing.allocator, "@sender:hs", "DEV1", "@agent:hs", "req-2")) orelse return error.MissingReplay;
    defer replay.deinit(testing.allocator);
    try testing.expectEqual(.accepted, replay.state);
    try testing.expect(replay.event != null);
    try testing.expectEqual(types.EventKind.task_accepted, std.meta.activeTag(replay.event.?.payload));
}

test "ReplayTracker looks up long agent and message ids without truncation" {
    const testing = std.testing;

    var tracker = ReplayTracker.init(testing.allocator);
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

    var event = types.BusinessEvent{
        .meta = .{
            .message_id = try testing.allocator.dupe(u8, "reply-3"),
            .agent_id = try testing.allocator.dupe(u8, "@agent:hs"),
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
        },
        .payload = .{ .tool_result = .{
            .call_id = try testing.allocator.dupe(u8, "call-1"),
            .status = .completed,
            .output_text = try testing.allocator.dupe(u8, "ok"),
            .structured_output = null,
            .error_code = null,
            .error_message = null,
        } },
    };
    defer event.deinit(testing.allocator);
    try tracker.recordTerminalReply("@sender:hs", "DEV1", long_agent_id, long_message_id, event);

    var replay = (try tracker.lookup(testing.allocator, "@sender:hs", "DEV1", long_agent_id, long_message_id)) orelse return error.MissingReplay;
    defer replay.deinit(testing.allocator);
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expect(replay.event != null);
}

test "ReplayTracker clears accepted replay without removing terminal reply" {
    const testing = std.testing;

    var tracker = ReplayTracker.init(testing.allocator);
    defer tracker.deinit();

    var accepted_event = types.BusinessEvent{
        .meta = .{
            .message_id = try testing.allocator.dupe(u8, "reply-accepted"),
            .agent_id = try testing.allocator.dupe(u8, "@agent:hs"),
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
        },
        .payload = .{ .task_accepted = .{ .task_id = try testing.allocator.dupe(u8, "task-accepted") } },
    };
    defer accepted_event.deinit(testing.allocator);
    try tracker.recordAcceptedReply("@sender:hs", "DEV1", "@agent:hs", "req-accepted", accepted_event);
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-accepted");
    try testing.expect((try tracker.lookup(testing.allocator, "@sender:hs", "DEV1", "@agent:hs", "req-accepted")) == null);

    var terminal_event = try types.BusinessEvent.initTaskResult(
        testing.allocator,
        "reply-terminal",
        "@agent:hs",
        "task-terminal",
        .completed,
        "ok",
        null,
        null,
        null,
    );
    defer terminal_event.deinit(testing.allocator);
    try tracker.recordTerminalReply("@sender:hs", "DEV1", "@agent:hs", "req-terminal", terminal_event);
    tracker.clearAccepted("@sender:hs", "DEV1", "@agent:hs", "req-terminal");
    var replay = (try tracker.lookup(testing.allocator, "@sender:hs", "DEV1", "@agent:hs", "req-terminal")) orelse return error.MissingReplay;
    defer replay.deinit(testing.allocator);
    try testing.expectEqual(.terminal_reply, replay.state);
    try testing.expect(replay.event != null);
}

test "ReplayTracker isolates replay state across sender contexts" {
    const testing = std.testing;

    var tracker = ReplayTracker.init(testing.allocator);
    defer tracker.deinit();

    var event = types.BusinessEvent{
        .meta = .{
            .message_id = try testing.allocator.dupe(u8, "reply-ctx"),
            .agent_id = try testing.allocator.dupe(u8, "@agent:hs"),
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
        },
        .payload = .{ .tool_result = .{
            .call_id = try testing.allocator.dupe(u8, "call-ctx"),
            .status = .completed,
            .output_text = try testing.allocator.dupe(u8, "ok"),
            .structured_output = null,
            .error_code = null,
            .error_message = null,
        } },
    };
    defer event.deinit(testing.allocator);
    try tracker.recordTerminalReply("@sender-a:hs", "DEV-A", "@agent:hs", "req-1", event);

    try testing.expect((try tracker.lookup(testing.allocator, "@sender-b:hs", "DEV-B", "@agent:hs", "req-1")) == null);
    var replay = (try tracker.lookup(testing.allocator, "@sender-a:hs", "DEV-A", "@agent:hs", "req-1")) orelse return error.MissingReplay;
    defer replay.deinit(testing.allocator);
    try testing.expectEqual(.terminal_reply, replay.state);
}
