const std = @import("std");

const execution_request_mod = @import("execution_request.zig");

pub const JsonObjectMap = std.json.ObjectMap;
pub const JsonValue = std.json.Value;

pub fn getString(args: JsonObjectMap, key: []const u8) ?[]const u8 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

pub const ToolResult = struct {
    success: bool,
    output: []const u8,
    error_msg: ?[]const u8 = null,

    pub fn ok(output: []const u8) ToolResult {
        return .{ .success = true, .output = output };
    }

    pub fn fail(err: []const u8) ToolResult {
        return .{ .success = false, .output = "", .error_msg = err };
    }
};

pub const Tool = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        execute: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, args: JsonObjectMap) anyerror!ToolResult,
        name: *const fn (ptr: *anyopaque) []const u8,
        description: *const fn (ptr: *anyopaque) []const u8,
        parameters_json: *const fn (ptr: *anyopaque) []const u8,
        deinit: ?*const fn (ptr: *anyopaque, allocator: std.mem.Allocator) void = null,
    };

    pub fn execute(self: Tool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        return self.vtable.execute(self.ptr, allocator, args);
    }

    pub fn name(self: Tool) []const u8 {
        return self.vtable.name(self.ptr);
    }

    pub fn description(self: Tool) []const u8 {
        return self.vtable.description(self.ptr);
    }

    pub fn parametersJson(self: Tool) []const u8 {
        return self.vtable.parameters_json(self.ptr);
    }

    pub fn deinit(self: Tool, allocator: std.mem.Allocator) void {
        if (self.vtable.deinit) |deinit_fn| deinit_fn(self.ptr, allocator);
    }
};

pub fn ToolVTable(comptime T: type) Tool.VTable {
    return .{
        .execute = &struct {
            fn f(ptr: *anyopaque, allocator: std.mem.Allocator, args: JsonObjectMap) anyerror!ToolResult {
                const self: *T = @ptrCast(@alignCast(ptr));
                return self.execute(allocator, args);
            }
        }.f,
        .name = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_name;
            }
        }.f,
        .description = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_description;
            }
        }.f,
        .parameters_json = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_params;
            }
        }.f,
        .deinit = &struct {
            fn f(ptr: *anyopaque, allocator: std.mem.Allocator) void {
                const self: *T = @ptrCast(@alignCast(ptr));
                allocator.destroy(self);
            }
        }.f,
    };
}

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

    fn findTool(tools: []const Tool, name: []const u8) ?Tool {
        for (tools) |tool| {
            if (std.ascii.eqlIgnoreCase(tool.name(), name)) return tool;
        }
        return null;
    }

    pub fn execute(
        self: *ToolExecutor,
        tools: []const Tool,
        request: execution_request_mod.ExecutionRequest,
    ) !ToolExecutionResult {
        if (request.mode != .tool_call) return error.UnsupportedExecutionMode;
        try request.validate();

        const call = request.payload.tool_call;
        const trimmed_tool_name = std.mem.trim(u8, call.tool_name, " \t\r\n");
        if (trimmed_tool_name.len == 0) return error.MissingToolName;

        const matched_tool = findTool(tools, trimmed_tool_name) orelse return error.UnknownTool;

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        errdefer arena.deinit();
        const arena_allocator = arena.allocator();

        const parsed = std.json.parseFromSlice(std.json.Value, arena_allocator, call.arguments_json, .{}) catch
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
};

test "tool executor runs configured tool case-insensitively" {
    const testing = std.testing;

    const EchoTool = struct {
        const Self = @This();
        pub const tool_name = "echo";
        pub const tool_description = "echo";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{\"message\":{\"type\":\"string\"}},\"required\":[\"message\"]}";
        pub const vtable = ToolVTable(Self);

        fn tool(self: *Self) Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
            const message = getString(args, "message") orelse return ToolResult.fail("Missing 'message' parameter");
            return .{
                .success = true,
                .output = try std.fmt.allocPrint(allocator, "echo:{s}", .{message}),
            };
        }
    };

    var tool_state = EchoTool{};
    const tools = [_]Tool{tool_state.tool()};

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
    var result = try executor.execute(&tools, request);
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

    try testing.expectError(error.UnknownTool, executor.execute(&.{}, request));
}

test "tool executor returns explicit invalid json failure" {
    const testing = std.testing;

    const NoopTool = struct {
        const Self = @This();
        pub const tool_name = "noop";
        pub const tool_description = "noop";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{}}";
        pub const vtable = ToolVTable(Self);

        fn tool(self: *Self) Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, _: std.mem.Allocator, _: JsonObjectMap) !ToolResult {
            return ToolResult.ok("noop");
        }
    };

    var tool_state = NoopTool{};
    const tools = [_]Tool{tool_state.tool()};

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

    try testing.expectError(error.InvalidToolArguments, executor.execute(&tools, request));
}
