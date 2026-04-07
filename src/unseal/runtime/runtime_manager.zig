const std = @import("std");

const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const runtime_mod = @import("runtime.zig");
const runtime_spec_mod = @import("runtime_spec.zig");

pub const RuntimeManager = struct {
    allocator: std.mem.Allocator,
    runtimes: std.StringHashMapUnmanaged(*runtime_mod.Runtime) = .empty,

    pub fn init(allocator: std.mem.Allocator) RuntimeManager {
        return .{
            .allocator = allocator,
            .runtimes = .empty,
        };
    }

    pub fn deinit(self: *RuntimeManager) void {
        var iterator = self.runtimes.iterator();
        while (iterator.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.allocator.destroy(entry.value_ptr.*);
            self.allocator.free(entry.key_ptr.*);
        }
        self.runtimes.deinit(self.allocator);
        self.* = undefined;
    }

    fn createRuntime(self: *RuntimeManager, spec: runtime_spec_mod.RuntimeSpec) !*runtime_mod.Runtime {
        const runtime_ptr = try self.allocator.create(runtime_mod.Runtime);
        errdefer self.allocator.destroy(runtime_ptr);

        runtime_ptr.* = try runtime_mod.Runtime.init(self.allocator, spec);
        errdefer runtime_ptr.deinit();

        return runtime_ptr;
    }

    fn ensureRuntime(
        self: *RuntimeManager,
        sender_user_id: []const u8,
        spec: runtime_spec_mod.RuntimeSpec,
    ) !*runtime_mod.Runtime {
        if (self.runtimes.getPtr(sender_user_id)) |runtime_ptr| {
            const reuse_decision = try execution_planner_mod.ExecutionPlanner.decideRuntimeReuse(runtime_ptr.*.spec().*, spec);
            if (reuse_decision == .reuse) return runtime_ptr.*;

            const next_runtime = try self.createRuntime(spec);
            errdefer {
                next_runtime.deinit();
                self.allocator.destroy(next_runtime);
            }

            runtime_ptr.*.deinit();
            self.allocator.destroy(runtime_ptr.*);
            runtime_ptr.* = next_runtime;
            return next_runtime;
        }

        const sender_key = try self.allocator.dupe(u8, sender_user_id);
        errdefer self.allocator.free(sender_key);

        const runtime_ptr = try self.createRuntime(spec);
        errdefer {
            runtime_ptr.deinit();
            self.allocator.destroy(runtime_ptr);
        }

        try self.runtimes.put(self.allocator, sender_key, runtime_ptr);
        return runtime_ptr;
    }

    pub fn executeConversationTurn(
        self: *RuntimeManager,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try spec.validate();
        try request.validate();

        var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(self.allocator, request);
        defer session_key.deinit(self.allocator);

        const runtime = try self.ensureRuntime(request.sender_user_id, spec);
        return try runtime.executeConversationTurn(request);
    }
};

test "runtime manager isolates sender users with identical specs" {
    const testing = std.testing;

    var spec = runtime_spec_mod.RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
    };
    defer spec.deinit(testing.allocator);

    var manager = RuntimeManager.init(testing.allocator);
    defer manager.deinit();

    var request_a = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "first prompt"),
            },
        },
    };
    defer request_a.deinit(testing.allocator);

    var request_b = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@bob:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-b"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "second prompt"),
            },
        },
    };
    defer request_b.deinit(testing.allocator);

    var result_a = try manager.executeConversationTurn(spec, request_a);
    defer result_a.deinit();
    var result_b = try manager.executeConversationTurn(spec, request_b);
    defer result_b.deinit();

    try testing.expectEqual(@as(usize, 1), result_a.session_turn_index);
    try testing.expectEqual(@as(usize, 1), result_b.session_turn_index);
    try testing.expect(std.mem.containsAtLeast(u8, result_b.assistant_output, 1, "previous_prompt=none"));
}
