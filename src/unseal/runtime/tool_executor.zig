const std = @import("std");

const a2d_types_mod = @import("../a2d/types.zig");
const execution_request_mod = @import("execution_request.zig");
pub const SharedTools = @import("tool_test_compat.zig");

pub const ToolExecutionResult = struct {
    arena: std.heap.ArenaAllocator,
    tool_name: []const u8,
    tool_call_id: ?[]const u8,
    success: bool,
    output: []const u8,

    pub fn deinit(self: *ToolExecutionResult) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const ToolExecutor = struct {
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) ToolExecutor {
        return .{ .allocator = allocator };
    }

    fn findTool(comptime ToolsApi: type, tools: []const ToolsApi.Tool, name: []const u8) ?ToolsApi.Tool {
        for (tools) |tool| {
            if (std.ascii.eqlIgnoreCase(tool.name(), name)) return tool;
        }
        return null;
    }

    fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
        const value = map.get(key) orelse return null;
        return switch (value) {
            .string => |slice| slice,
            else => null,
        };
    }

    fn roomIdFromD2DPayload(allocator: std.mem.Allocator, payload: ?a2d_types_mod.D2DPayload) !?[]u8 {
        if (payload) |value| return try allocator.dupe(u8, value.room_id);
        return null;
    }

    fn deriveThreadIdFromD2DPayload(
        allocator: std.mem.Allocator,
        payload: ?a2d_types_mod.D2DPayload,
    ) !?[]u8 {
        const value = payload orelse return null;
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, value.content_json, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return null,
        };
        defer parsed.deinit();

        const obj = switch (parsed.value) {
            .object => |map| map,
            else => return null,
        };

        if (getStringField(obj, "thread_id")) |thread_id| return try allocator.dupe(u8, thread_id);
        if (getStringField(obj, "threadId")) |thread_id| return try allocator.dupe(u8, thread_id);
        if (obj.get("m.relates_to")) |relates_to_value| {
            const relates_to = switch (relates_to_value) {
                .object => |map| map,
                else => return null,
            };
            if (getStringField(relates_to, "event_id")) |event_id| return try allocator.dupe(u8, event_id);
        }
        return null;
    }

    pub fn execute(
        self: *ToolExecutor,
        comptime ToolsApi: type,
        tools: []const ToolsApi.Tool,
        request: execution_request_mod.ExecutionRequest,
    ) !ToolExecutionResult {
        if (request.mode != .tool_call) return error.UnsupportedExecutionMode;
        try request.validate();

        const call = request.payload.tool_call;
        const trimmed_tool_name = std.mem.trim(u8, call.tool_name, " \t\r\n");
        if (trimmed_tool_name.len == 0) return error.MissingToolName;

        const matched_tool = findTool(ToolsApi, tools, trimmed_tool_name) orelse return error.UnknownTool;

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        errdefer arena.deinit();
        const arena_allocator = arena.allocator();

        const parsed = std.json.parseFromSlice(ToolsApi.JsonValue, arena_allocator, call.arguments_json, .{}) catch
            return error.InvalidToolArguments;
        defer parsed.deinit();

        const args = switch (parsed.value) {
            .object => |object| object,
            else => return error.InvalidToolArguments,
        };

        const tool_name = try arena_allocator.dupe(u8, matched_tool.name());
        const tool_call_id = if (call.call_id) |value| try arena_allocator.dupe(u8, value) else null;

        const execution = matched_tool.execute(arena_allocator, args) catch |err| {
            return .{
                .arena = arena,
                .tool_name = tool_name,
                .tool_call_id = tool_call_id,
                .success = false,
                .output = try arena_allocator.dupe(u8, @errorName(err)),
            };
        };

        const output = if (execution.success) execution.output else (execution.error_msg orelse execution.output);
        return .{
            .arena = arena,
            .tool_name = tool_name,
            .tool_call_id = tool_call_id,
            .success = execution.success,
            .output = output,
        };
    }

    pub fn buildToolExecutionRequest(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        payload: a2d_types_mod.ToolExecuteCommand,
    ) !execution_request_mod.ExecutionRequest {
        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try allocator.dupe(u8, sender_user_id),
            .sender_device_id = try allocator.dupe(u8, sender_device_id),
            .agent_id = try allocator.dupe(u8, agent_id),
            .mode = .tool_call,
            .room_id = try roomIdFromD2DPayload(allocator, payload.d2d_payload),
            .thread_id = try deriveThreadIdFromD2DPayload(allocator, payload.d2d_payload),
            .payload = .{
                .tool_call = .{
                    .call_id = try allocator.dupe(u8, payload.call_id),
                    .tool_name = try allocator.dupe(u8, payload.tool_name),
                    .arguments_json = try allocator.dupe(u8, payload.arguments_json),
                },
            },
        };
        errdefer request.deinit(allocator);
        try request.validate();
        return request;
    }
};

test "tool executor runs configured tool case-insensitively" {
    const testing = std.testing;

    const EchoTool = struct {
        const Self = @This();
        pub const tool_name = "echo";
        pub const tool_description = "echo";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{\"message\":{\"type\":\"string\"}},\"required\":[\"message\"]}";
        pub const vtable = SharedTools.ToolVTable(Self);

        fn tool(self: *Self) SharedTools.Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, allocator: std.mem.Allocator, args: SharedTools.JsonObjectMap) !SharedTools.ToolResult {
            const message = SharedTools.getString(args, "message") orelse return SharedTools.ToolResult.fail("Missing 'message' parameter");
            return .{
                .success = true,
                .output = try std.fmt.allocPrint(allocator, "echo:{s}", .{message}),
            };
        }
    };

    var tool_state = EchoTool{};
    const tools = [_]SharedTools.Tool{tool_state.tool()};

    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = try testing.allocator.dupe(u8, "call-1"),
                .tool_name = try testing.allocator.dupe(u8, "ECHO"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"message\":\"hello\"}"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    var executor = ToolExecutor.init(testing.allocator);
    var result = try executor.execute(SharedTools, &tools, request);
    defer result.deinit();

    try testing.expect(result.success);
    try testing.expectEqualStrings("echo", result.tool_name);
    try testing.expectEqualStrings("echo:hello", result.output);
    try testing.expectEqualStrings("call-1", result.tool_call_id.?);
}

test "tool executor returns explicit unknown tool failure" {
    const testing = std.testing;

    var executor = ToolExecutor.init(testing.allocator);

    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = null,
                .tool_name = try testing.allocator.dupe(u8, "missing_tool"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"message\":\"hello\"}"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    try testing.expectError(error.UnknownTool, executor.execute(SharedTools, &[_]SharedTools.Tool{}, request));
}

test "tool executor returns explicit invalid json failure" {
    const testing = std.testing;

    const NoopTool = struct {
        const Self = @This();
        pub const tool_name = "noop";
        pub const tool_description = "noop";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{}}";
        pub const vtable = SharedTools.ToolVTable(Self);

        fn tool(self: *Self) SharedTools.Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, _: std.mem.Allocator, _: SharedTools.JsonObjectMap) !SharedTools.ToolResult {
            return SharedTools.ToolResult.ok("noop");
        }
    };

    var tool_state = NoopTool{};
    const tools = [_]SharedTools.Tool{tool_state.tool()};

    var executor = ToolExecutor.init(testing.allocator);

    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = null,
                .tool_name = try testing.allocator.dupe(u8, "noop"),
                .arguments_json = try testing.allocator.dupe(u8, "not-json"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    try testing.expectError(error.InvalidToolArguments, executor.execute(SharedTools, &tools, request));
}

test "tool executor rejects valid json arguments that are not objects" {
    const testing = std.testing;

    const NoopTool = struct {
        const Self = @This();
        pub const tool_name = "noop";
        pub const tool_description = "noop";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{}}";
        pub const vtable = SharedTools.ToolVTable(Self);

        fn tool(self: *Self) SharedTools.Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, _: std.mem.Allocator, _: SharedTools.JsonObjectMap) !SharedTools.ToolResult {
            return SharedTools.ToolResult.ok("noop");
        }
    };

    const invalid_argument_values = [_][]const u8{ "[]", "null", "\"str\"" };

    for (invalid_argument_values) |arguments_json| {
        var tool_state = NoopTool{};
        const tools = [_]SharedTools.Tool{tool_state.tool()};

        var executor = ToolExecutor.init(testing.allocator);

        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
            .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .tool_call,
            .room_id = try testing.allocator.dupe(u8, "!room:a"),
            .thread_id = null,
            .payload = .{
                .tool_call = .{
                    .call_id = null,
                    .tool_name = try testing.allocator.dupe(u8, "noop"),
                    .arguments_json = try testing.allocator.dupe(u8, arguments_json),
                },
            },
        };
        defer request.deinit(testing.allocator);

        try testing.expectError(error.InvalidToolArguments, executor.execute(SharedTools, &tools, request));
    }
}
