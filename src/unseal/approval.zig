//! Unseal approval subsystem — first_task approval mode.
//!
//! In `first_task` mode the first task.execute from each sender device
//! requires explicit D2D approval; subsequent tasks from the same sender
//! within the same process lifetime are auto-approved.
//!
//! The approval flow:
//!   1. `ApprovalTable.needsApproval(sender)` — returns true the first time
//!      a given sender string is seen (and marks it as pending).
//!   2. The caller sends an `io.unseal.d2d` auth request to the approver
//!      devices via `MatrixClient.sendToDevice`.
//!   3. During the sync loop, incoming `io.unseal.d2d` events are routed to
//!      `ApprovalTable.handleAuthResponse` which records the decision.
//!   4. The caller polls `ApprovalTable.decisionFor(sender, request_id)` until
//!      a decision arrives or the timeout elapses.
//!   5. On approval the sender is added to the allow-list; on denial the task
//!      is dropped and the sender remains denied (will require approval again
//!      next process start).
//!
//! Thread safety: all public methods are mutex-protected.

const builtin = @import("builtin");
const std = @import("std");
const std_compat = @import("compat");

const d2d_mod = if (builtin.is_test) test_d2d else @import("protocol/d2d.zig");

const log = std.log.scoped(.unseal_approval);

pub fn buildSenderDeviceKey(
    allocator: std.mem.Allocator,
    user_id: []const u8,
    device_id: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ user_id, device_id });
}

const test_d2d = struct {
    pub const D2DAuthRequestContent = struct {
        request_id: []u8,
        task_id: []u8,
        capability: []u8,
        payload_preview: ?[]u8,
        requested_at: i64,
        timeout_ms: u32,

        pub fn deinit(self: *D2DAuthRequestContent, allocator: std.mem.Allocator) void {
            allocator.free(self.request_id);
            allocator.free(self.task_id);
            allocator.free(self.capability);
            if (self.payload_preview) |pp| allocator.free(pp);
        }
    };

    pub const D2DAuthResponseContent = struct {
        request_id: []u8,
        approved: bool,
        reason: ?[]u8,
        responded_at: i64,

        pub fn deinit(self: *D2DAuthResponseContent, allocator: std.mem.Allocator) void {
            allocator.free(self.request_id);
            if (self.reason) |reason| allocator.free(reason);
        }
    };

    pub fn parseD2DAuthResponse(allocator: std.mem.Allocator, json: []const u8) !D2DAuthResponseContent {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;

        const request_id = try allocator.dupe(u8, (obj.get("request_id") orelse return error.MissingRequestId).string);
        errdefer allocator.free(request_id);
        const approved = if (obj.get("approved")) |value| switch (value) {
            .bool => |b| b,
            else => return error.ExpectedJsonBool,
        } else return error.MissingApproved;
        const reason: ?[]u8 = if (obj.get("reason")) |value|
            switch (value) {
                .string => |s| try allocator.dupe(u8, s),
                .null => null,
                else => return error.ExpectedJsonString,
            }
        else
            null;
        errdefer if (reason) |value| allocator.free(value);
        const responded_at = if (obj.get("responded_at")) |value| switch (value) {
            .integer => |i| i,
            else => return error.ExpectedJsonInteger,
        } else return error.MissingRespondedAt;

        return .{
            .request_id = request_id,
            .approved = approved,
            .reason = reason,
            .responded_at = responded_at,
        };
    }

    pub fn serializeD2DAuthRequest(allocator: std.mem.Allocator, content: D2DAuthRequestContent) ![]u8 {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        const w = buf.writer(allocator);

        try w.print("{{\"request_id\":{f},\"task_id\":{f},\"capability\":{f}", .{
            std.json.fmt(content.request_id, .{}),
            std.json.fmt(content.task_id, .{}),
            std.json.fmt(content.capability, .{}),
        });
        if (content.payload_preview) |pp| {
            try w.print(",\"payload_preview\":{f}", .{std.json.fmt(pp, .{})});
        } else {
            try w.writeAll(",\"payload_preview\":null");
        }
        try w.print(",\"requested_at\":{d},\"timeout_ms\":{d}}}", .{
            content.requested_at,
            content.timeout_ms,
        });
        return buf.toOwnedSlice(allocator);
    }
};

const SenderState = enum {
    pending,
    approved,
    denied,
};

const PendingRequest = struct {
    request_id: []u8,
    sent_at_ms: i64,
};

pub const ApprovalTable = struct {
    allocator: std.mem.Allocator,
    mutex: std.Thread.Mutex,
    states: std.StringHashMap(SenderState),
    pending: std.StringHashMap(PendingRequest),

    pub fn init(allocator: std.mem.Allocator) ApprovalTable {
        return .{
            .allocator = allocator,
            .mutex = .{},
            .states = std.StringHashMap(SenderState).init(allocator),
            .pending = std.StringHashMap(PendingRequest).init(allocator),
        };
    }

    pub fn deinit(self: *ApprovalTable) void {
        var pit = self.pending.iterator();
        while (pit.next()) |kv| {
            self.allocator.free(kv.value_ptr.request_id);
            self.allocator.free(kv.key_ptr.*);
        }
        self.pending.deinit();

        var sit = self.states.iterator();
        while (sit.next()) |kv| {
            self.allocator.free(kv.key_ptr.*);
        }
        self.states.deinit();
    }

    pub fn needsApproval(self: *ApprovalTable, sender_key: []const u8) !bool {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.states.get(sender_key)) |state| {
            return switch (state) {
                .pending => true,
                .approved => false,
                .denied => true,
            };
        }

        const key = try self.allocator.dupe(u8, sender_key);
        errdefer self.allocator.free(key);
        try self.states.put(key, .pending);
        return true;
    }

    pub fn recordPendingRequest(
        self: *ApprovalTable,
        sender_key: []const u8,
        request_id: []const u8,
    ) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.pending.fetchRemove(sender_key)) |removed| {
            self.allocator.free(removed.value.request_id);
            self.allocator.free(@constCast(removed.key));
        }

        const key = try self.allocator.dupe(u8, sender_key);
        errdefer self.allocator.free(key);
        const req_id = try self.allocator.dupe(u8, request_id);
        errdefer self.allocator.free(req_id);

        try self.pending.put(key, PendingRequest{
            .request_id = req_id,
            .sent_at_ms = std_compat.time.milliTimestamp(),
        });
    }

    pub fn clearPendingRequest(self: *ApprovalTable, sender_key: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.pending.fetchRemove(sender_key)) |removed| {
            self.allocator.free(removed.value.request_id);
            self.allocator.free(@constCast(removed.key));
        }
        if (self.states.fetchRemove(sender_key)) |removed| {
            self.allocator.free(@constCast(removed.key));
        }
    }

    pub fn handleAuthResponse(
        self: *ApprovalTable,
        allocator: std.mem.Allocator,
        response_json: []const u8,
    ) !bool {
        var resp = try d2d_mod.parseD2DAuthResponse(allocator, response_json);
        defer resp.deinit(allocator);

        self.mutex.lock();
        defer self.mutex.unlock();

        var sender_key: ?[]const u8 = null;
        var pit = self.pending.iterator();
        while (pit.next()) |kv| {
            if (std.mem.eql(u8, kv.value_ptr.request_id, resp.request_id)) {
                sender_key = kv.key_ptr.*;
                break;
            }
        }

        const sk = sender_key orelse return false;
        const new_state: SenderState = if (resp.approved) .approved else .denied;
        if (self.states.getPtr(sk)) |ptr| {
            ptr.* = new_state;
        } else {
            const k2 = try self.allocator.dupe(u8, sk);
            errdefer self.allocator.free(k2);
            try self.states.put(k2, new_state);
        }

        if (self.pending.fetchRemove(sk)) |removed| {
            log.info("D2D auth response: sender={s} approved={}", .{ removed.key, resp.approved });
            self.allocator.free(removed.value.request_id);
            self.allocator.free(@constCast(removed.key));
            return true;
        }
        log.warn("D2D auth response matched request_id={s} but pending entry was missing", .{resp.request_id});
        return false;
    }

    pub fn decisionFor(self: *ApprovalTable, sender_key: []const u8) SenderState {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.states.get(sender_key) orelse .pending;
    }

    pub fn approve(self: *ApprovalTable, sender_key: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.states.getPtr(sender_key)) |ptr| {
            ptr.* = .approved;
        } else {
            const k = try self.allocator.dupe(u8, sender_key);
            errdefer self.allocator.free(k);
            try self.states.put(k, .approved);
        }
    }

    pub fn pendingCount(self: *ApprovalTable) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        var count: usize = 0;
        var it = self.states.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* == .pending) count += 1;
        }
        return count;
    }
};

pub fn buildAuthRequestJson(
    allocator: std.mem.Allocator,
    request_id: []const u8,
    sender_key: []const u8,
    prompt_preview: ?[]const u8,
    timeout_ms: u32,
) ![]u8 {
    const request_id_owned = try allocator.dupe(u8, request_id);
    errdefer allocator.free(request_id_owned);
    const task_id_owned = try allocator.dupe(u8, sender_key);
    errdefer allocator.free(task_id_owned);
    const capability_owned = try allocator.dupe(u8, "task.execute");
    errdefer allocator.free(capability_owned);
    const preview_owned: ?[]u8 = if (prompt_preview) |pp| blk: {
        const duped = try allocator.dupe(u8, pp);
        break :blk duped;
    } else null;
    errdefer if (preview_owned) |value| allocator.free(value);

    var req = d2d_mod.D2DAuthRequestContent{
        .request_id = request_id_owned,
        .task_id = task_id_owned,
        .capability = capability_owned,
        .payload_preview = preview_owned,
        .requested_at = std_compat.time.milliTimestamp(),
        .timeout_ms = timeout_ms,
    };
    defer req.deinit(allocator);

    return d2d_mod.serializeD2DAuthRequest(allocator, req);
}

pub fn generateRequestId(allocator: std.mem.Allocator) ![]u8 {
    var rand_bytes: [8]u8 = undefined;
    std.crypto.random.bytes(&rand_bytes);
    return std.fmt.allocPrint(allocator, "req-{x}", .{rand_bytes});
}

test "ApprovalTable: first-time sender needs approval and is marked pending" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@alice:example.org", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);
    const needs = try table.needsApproval(sender_key);
    try std.testing.expect(needs);
    try std.testing.expectEqual(SenderState.pending, table.decisionFor(sender_key));
    try std.testing.expectEqual(@as(usize, 1), table.pendingCount());
}

test "ApprovalTable: approved sender does not need approval" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@bob:example.org", "BOBDEV");
    defer std.testing.allocator.free(sender_key);
    try table.approve(sender_key);
    const needs = try table.needsApproval(sender_key);
    try std.testing.expect(!needs);
}

test "ApprovalTable: approval state is per device key" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const alice_dev1 = try buildSenderDeviceKey(std.testing.allocator, "@alice:example.org", "DEV1");
    defer std.testing.allocator.free(alice_dev1);
    const alice_dev2 = try buildSenderDeviceKey(std.testing.allocator, "@alice:example.org", "DEV2");
    defer std.testing.allocator.free(alice_dev2);

    try std.testing.expect(try table.needsApproval(alice_dev1));
    try std.testing.expect(try table.needsApproval(alice_dev2));
    try table.approve(alice_dev1);

    try std.testing.expectEqual(SenderState.approved, table.decisionFor(alice_dev1));
    try std.testing.expectEqual(SenderState.pending, table.decisionFor(alice_dev2));
}

test "ApprovalTable: handleAuthResponse approves sender" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@carol:example.org", "CAROLDEV");
    defer std.testing.allocator.free(sender_key);
    _ = try table.needsApproval(sender_key);
    try table.recordPendingRequest(sender_key, "req-abc123");

    const resp_json =
        \\{"request_id":"req-abc123","approved":true,"responded_at":1712345680}
    ;
    const matched = try table.handleAuthResponse(std.testing.allocator, resp_json);
    try std.testing.expect(matched);
    try std.testing.expectEqual(SenderState.approved, table.decisionFor(sender_key));
    try std.testing.expectEqual(@as(usize, 0), table.pendingCount());
}

test "ApprovalTable: handleAuthResponse denies sender" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@dave:example.org", "DAVEDEV");
    defer std.testing.allocator.free(sender_key);
    _ = try table.needsApproval(sender_key);
    try table.recordPendingRequest(sender_key, "req-denied");

    const resp_json =
        \\{"request_id":"req-denied","approved":false,"reason":"Rejected","responded_at":1712345690}
    ;
    const matched = try table.handleAuthResponse(std.testing.allocator, resp_json);
    try std.testing.expect(matched);
    try std.testing.expectEqual(SenderState.denied, table.decisionFor(sender_key));
}

test "ApprovalTable: unknown request_id returns false" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    const resp_json =
        \\{"request_id":"req-unknown","approved":true,"responded_at":1712345700}
    ;
    const matched = try table.handleAuthResponse(std.testing.allocator, resp_json);
    try std.testing.expect(!matched);
}

test "buildAuthRequestJson: produces valid JSON with preview" {
    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@alice:example.org", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);

    const json = try buildAuthRequestJson(
        std.testing.allocator,
        "req-test-1",
        sender_key,
        "run my script",
        30000,
    );
    defer std.testing.allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "req-test-1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "task.execute") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "run my script") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "@alice:example.org/ALICEDEV") != null);
}

test "buildAuthRequestJson: partial allocation failure does not leak" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    failing.fail_index = 3;
    const allocator = failing.allocator();

    const sender_key = try buildSenderDeviceKey(std.testing.allocator, "@alice:example.org", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);

    const result = buildAuthRequestJson(allocator, "req-fail", sender_key, "preview", 30000);
    if (result) |json| {
        defer allocator.free(json);
        try std.testing.expect(false);
    } else |err| {
        try std.testing.expectEqual(error.OutOfMemory, err);
    }
}

test "generateRequestId: produces non-empty unique string" {
    const id1 = try generateRequestId(std.testing.allocator);
    defer std.testing.allocator.free(id1);
    const id2 = try generateRequestId(std.testing.allocator);
    defer std.testing.allocator.free(id2);

    try std.testing.expect(id1.len > 0);
    try std.testing.expect(!std.mem.eql(u8, id1, id2));
}
