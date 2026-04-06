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

const d2d_mod = if (builtin.is_test) test_d2d else @import("../protocol/d2d.zig");

const log = std.log.scoped(.unseal_approval);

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

    pub fn needsApproval(self: *ApprovalTable, sender: []const u8) !bool {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.states.get(sender)) |state| {
            return switch (state) {
                .pending => true,
                .approved => false,
                .denied => true,
            };
        }

        const key = try self.allocator.dupe(u8, sender);
        errdefer self.allocator.free(key);
        try self.states.put(key, .pending);
        return true;
    }

    pub fn recordPendingRequest(
        self: *ApprovalTable,
        sender: []const u8,
        request_id: []const u8,
    ) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.pending.getEntry(sender)) |entry| {
            self.allocator.free(entry.value_ptr.request_id);
            self.allocator.free(entry.key_ptr.*);
            _ = self.pending.remove(sender);
        }

        const key = try self.allocator.dupe(u8, sender);
        errdefer self.allocator.free(key);
        const req_id = try self.allocator.dupe(u8, request_id);
        errdefer self.allocator.free(req_id);

        try self.pending.put(key, PendingRequest{
            .request_id = req_id,
            .sent_at_ms = std.time.milliTimestamp(),
        });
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

        // IMPORTANT: remove the entry before freeing its key memory.
        if (self.pending.getEntry(sk)) |entry| {
            const key_to_free = entry.key_ptr.*;
            const req_id_to_free = entry.value_ptr.request_id;
            _ = self.pending.remove(sk);
            self.allocator.free(req_id_to_free);
            self.allocator.free(key_to_free);
        }

        log.info("D2D auth response: sender={s} approved={}", .{ sk, resp.approved });
        return true;
    }

    pub fn decisionFor(self: *ApprovalTable, sender: []const u8) SenderState {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.states.get(sender) orelse .pending;
    }

    pub fn approve(self: *ApprovalTable, sender: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.states.getPtr(sender)) |ptr| {
            ptr.* = .approved;
        } else {
            const k = try self.allocator.dupe(u8, sender);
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
    sender: []const u8,
    prompt_preview: ?[]const u8,
    timeout_ms: u32,
) ![]u8 {
    var req = d2d_mod.D2DAuthRequestContent{
        .request_id = try allocator.dupe(u8, request_id),
        .task_id = try allocator.dupe(u8, sender),
        .capability = try allocator.dupe(u8, "task.execute"),
        .payload_preview = if (prompt_preview) |pp| try allocator.dupe(u8, pp) else null,
        .requested_at = std.time.milliTimestamp(),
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

    const needs = try table.needsApproval("@alice:example.org");
    try std.testing.expect(needs);
    try std.testing.expectEqual(SenderState.pending, table.decisionFor("@alice:example.org"));
    try std.testing.expectEqual(@as(usize, 1), table.pendingCount());
}

test "ApprovalTable: approved sender does not need approval" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    try table.approve("@bob:example.org");
    const needs = try table.needsApproval("@bob:example.org");
    try std.testing.expect(!needs);
}

test "ApprovalTable: handleAuthResponse approves sender" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    _ = try table.needsApproval("@carol:example.org");
    try table.recordPendingRequest("@carol:example.org", "req-abc123");

    const resp_json =
        \\{"request_id":"req-abc123","approved":true,"responded_at":1712345680}
    ;
    const matched = try table.handleAuthResponse(std.testing.allocator, resp_json);
    try std.testing.expect(matched);
    try std.testing.expectEqual(SenderState.approved, table.decisionFor("@carol:example.org"));
    try std.testing.expectEqual(@as(usize, 0), table.pendingCount());
}

test "ApprovalTable: handleAuthResponse denies sender" {
    var table = ApprovalTable.init(std.testing.allocator);
    defer table.deinit();

    _ = try table.needsApproval("@dave:example.org");
    try table.recordPendingRequest("@dave:example.org", "req-denied");

    const resp_json =
        \\{"request_id":"req-denied","approved":false,"reason":"Rejected","responded_at":1712345690}
    ;
    const matched = try table.handleAuthResponse(std.testing.allocator, resp_json);
    try std.testing.expect(matched);
    try std.testing.expectEqual(SenderState.denied, table.decisionFor("@dave:example.org"));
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
    const json = try buildAuthRequestJson(
        std.testing.allocator,
        "req-test-1",
        "@alice:example.org",
        "run my script",
        30000,
    );
    defer std.testing.allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "req-test-1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "task.execute") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "run my script") != null);
}

test "generateRequestId: produces non-empty unique string" {
    const id1 = try generateRequestId(std.testing.allocator);
    defer std.testing.allocator.free(id1);
    const id2 = try generateRequestId(std.testing.allocator);
    defer std.testing.allocator.free(id2);

    try std.testing.expect(id1.len > 0);
    try std.testing.expect(!std.mem.eql(u8, id1, id2));
}
