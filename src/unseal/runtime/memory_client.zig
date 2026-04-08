const std = @import("std");

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn parseOptionalStringValue(allocator: std.mem.Allocator, value: ?std.json.Value) !?[]u8 {
    if (value) |json_value| {
        return switch (json_value) {
            .null => null,
            .string => |s| try allocator.dupe(u8, s),
            else => return error.InvalidWorkingMemoryResponse,
        };
    }
    return null;
}

fn appendUrlEncoded(writer: anytype, text: []const u8) !void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try writer.writeByte(c);
        } else {
            const upper = "0123456789ABCDEF";
            try writer.writeAll(&.{ '%', upper[(c >> 4) & 0x0F], upper[c & 0x0F] });
        }
    }
}

fn buildEncodedPath(allocator: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    const writer = out.writer(allocator);
    for (parts, 0..) |part, index| {
        if ((index & 1) == 0) {
            try writer.writeAll(part);
        } else {
            try appendUrlEncoded(writer, part);
        }
    }
    return out.toOwnedSlice(allocator);
}

pub const SendRequestFn = *const fn (
    ctx: *anyopaque,
    allocator: std.mem.Allocator,
    method: []const u8,
    path: []const u8,
    body_json: ?[]const u8,
) anyerror![]u8;

pub const WorkingMemoryDocument = struct {
    working_memory: ?[]u8,

    pub fn deinit(self: *WorkingMemoryDocument, allocator: std.mem.Allocator) void {
        if (self.working_memory) |value| allocator.free(value);
        self.* = .{ .working_memory = null };
    }
};

pub const WorkingMemoryUpdateRequest = struct {
    working_memory: []const u8,
};

pub const WorkingMemoryUpdateResult = struct {
    success: bool,
};

pub const MemoryClient = struct {
    allocator: std.mem.Allocator,
    transport_ctx: *anyopaque,
    send_request: SendRequestFn,

    pub fn init(allocator: std.mem.Allocator, transport_ctx: *anyopaque, send_request: SendRequestFn) MemoryClient {
        return .{
            .allocator = allocator,
            .transport_ctx = transport_ctx,
            .send_request = send_request,
        };
    }

    fn buildUpdateBody(self: *MemoryClient, request: WorkingMemoryUpdateRequest) ![]u8 {
        return std.fmt.allocPrint(
            self.allocator,
            "{{\"workingMemory\":{f}}}",
            .{std.json.fmt(request.working_memory, .{})},
        );
    }

    fn parseWorkingMemoryDocument(self: *MemoryClient, body_json: []const u8) !WorkingMemoryDocument {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body_json, .{});
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.InvalidWorkingMemoryResponse,
        };

        if (!obj.contains("workingMemory")) return error.MissingWorkingMemory;
        const working_memory = try parseOptionalStringValue(self.allocator, obj.get("workingMemory"));
        return .{ .working_memory = working_memory };
    }

    fn parseWorkingMemoryUpdateResult(self: *MemoryClient, body_json: []const u8) !WorkingMemoryUpdateResult {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body_json, .{});
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.InvalidWorkingMemoryUpdateResponse,
        };

        const success_value = obj.get("success") orelse return error.MissingWorkingMemoryUpdateSuccess;
        const success = switch (success_value) {
            .bool => |value| value,
            else => return error.InvalidWorkingMemoryUpdateResponse,
        };
        return .{ .success = success };
    }

    pub fn getAgentWorkingMemory(self: *MemoryClient, agent_id: []const u8) !WorkingMemoryDocument {
        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/agents/", agent_id, "/working-memory" });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "GET", path, null);
        defer self.allocator.free(response_body);
        return self.parseWorkingMemoryDocument(response_body);
    }

    pub fn updateAgentWorkingMemory(
        self: *MemoryClient,
        agent_id: []const u8,
        request: WorkingMemoryUpdateRequest,
    ) !WorkingMemoryUpdateResult {
        const body_json = try self.buildUpdateBody(request);
        defer self.allocator.free(body_json);

        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/agents/", agent_id, "/working-memory" });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "PUT", path, body_json);
        defer self.allocator.free(response_body);
        return self.parseWorkingMemoryUpdateResult(response_body);
    }

    pub fn getRoomWorkingMemory(self: *MemoryClient, room_id: []const u8) !WorkingMemoryDocument {
        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/rooms/", room_id, "/working-memory" });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "GET", path, null);
        defer self.allocator.free(response_body);
        return self.parseWorkingMemoryDocument(response_body);
    }

    pub fn updateRoomWorkingMemory(
        self: *MemoryClient,
        room_id: []const u8,
        request: WorkingMemoryUpdateRequest,
    ) !WorkingMemoryUpdateResult {
        const body_json = try self.buildUpdateBody(request);
        defer self.allocator.free(body_json);

        const path = try buildEncodedPath(self.allocator, &.{ "/chatbot/v1/rooms/", room_id, "/working-memory" });
        defer self.allocator.free(path);

        const response_body = try self.send_request(self.transport_ctx, self.allocator, "PUT", path, body_json);
        defer self.allocator.free(response_body);
        return self.parseWorkingMemoryUpdateResult(response_body);
    }
};

const CaptureState = struct {
    allocator: std.mem.Allocator,
    body: []const u8 = "{}",
    status: u16 = 200,
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    body_copy: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.body_copy) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(_: *anyopaque, allocator: std.mem.Allocator, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
    const state = capture_state orelse return error.MissingCaptureState;
    if (state.method) |value| state.allocator.free(value);
    if (state.url) |value| state.allocator.free(value);
    if (state.body_copy) |value| state.allocator.free(value);

    state.method = try state.allocator.dupe(u8, method);
    state.url = try state.allocator.dupe(u8, path);
    state.body_copy = if (body_json) |body| try state.allocator.dupe(u8, body) else null;
    return try allocator.dupe(u8, state.body);
}

test "MemoryClient routes and parses agent working memory" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"workingMemory\":\"remember this\"}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var memory_client = MemoryClient.init(testing.allocator, undefined, captureTransport);

    var document = try memory_client.getAgentWorkingMemory("@agent:hs");
    defer document.deinit(testing.allocator);

    try testing.expectEqualStrings("GET", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/agents/%40agent%3Ahs/working-memory", state.url.?);
    try testing.expectEqualStrings("remember this", document.working_memory.?);
}

test "MemoryClient updates agent working memory with typed JSON body" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"success\":true}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var memory_client = MemoryClient.init(testing.allocator, undefined, captureTransport);

    const result = try memory_client.updateAgentWorkingMemory("@agent:hs", .{ .working_memory = "agent note" });
    try testing.expect(result.success);
    try testing.expectEqualStrings("PUT", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/agents/%40agent%3Ahs/working-memory", state.url.?);
    try testing.expectEqualStrings("{\"workingMemory\":\"agent note\"}", state.body_copy.?);
}

test "MemoryClient routes and parses room working memory" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"workingMemory\":null}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var memory_client = MemoryClient.init(testing.allocator, undefined, captureTransport);

    var document = try memory_client.getRoomWorkingMemory("!room:hs");
    defer document.deinit(testing.allocator);

    try testing.expectEqualStrings("GET", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/rooms/%21room%3Ahs/working-memory", state.url.?);
    try testing.expect(document.working_memory == null);
}

test "MemoryClient updates room working memory with typed JSON body" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"success\":true}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var memory_client = MemoryClient.init(testing.allocator, undefined, captureTransport);

    const result = try memory_client.updateRoomWorkingMemory("!room:hs", .{ .working_memory = "room note" });
    try testing.expect(result.success);
    try testing.expectEqualStrings("PUT", state.method.?);
    try testing.expectEqualStrings("/chatbot/v1/rooms/%21room%3Ahs/working-memory", state.url.?);
    try testing.expectEqualStrings("{\"workingMemory\":\"room note\"}", state.body_copy.?);
}

test "MemoryClient reports explicit errors for malformed responses" {
    const testing = std.testing;
    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"workingMemory\":{}}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var memory_client = MemoryClient.init(testing.allocator, undefined, captureTransport);

    try testing.expectError(error.InvalidWorkingMemoryResponse, memory_client.getRoomWorkingMemory("!room:hs"));
}
