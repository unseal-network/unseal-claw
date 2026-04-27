const std = @import("std");
const std_compat = @import("compat");

const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const live_runtime_host_mod = @import("live_runtime_host.zig");
const runtime_mod = @import("runtime.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const a2d_debug_mod = @import("a2d_debug.zig");
const thread_stacks = @import("../../thread_stacks.zig");
const log = std.log.scoped(.unseal_runtime_manager);

const MAX_CACHED_RUNTIMES: usize = 16;

fn updateBytes(hasher: anytype, bytes: []const u8) void {
    var len_buf: [@sizeOf(u64)]u8 = undefined;
    std.mem.writeInt(u64, &len_buf, @intCast(bytes.len), .little);
    hasher.update(&len_buf);
    hasher.update(bytes);
}

pub const RuntimeManager = struct {
    allocator: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    runtimes: std.StringHashMapUnmanaged(*live_runtime_host_mod.LiveRuntimeHost) = .empty,
    runtime_order: std.ArrayListUnmanaged([]const u8) = .empty,

    pub fn init(allocator: std.mem.Allocator) RuntimeManager {
        return .{
            .allocator = allocator,
            .runtimes = .empty,
            .runtime_order = .empty,
        };
    }

    pub fn deinit(self: *RuntimeManager) void {
        self.mutex.lock();

        var iterator = self.runtimes.iterator();
        while (iterator.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.allocator.destroy(entry.value_ptr.*);
            self.allocator.free(entry.key_ptr.*);
        }
        self.runtimes.deinit(self.allocator);
        self.runtime_order.deinit(self.allocator);
        self.mutex.unlock();
        self.* = undefined;
    }

    fn createRuntime(self: *RuntimeManager, spec: runtime_spec_mod.RuntimeSpec) !*live_runtime_host_mod.LiveRuntimeHost {
        const runtime_ptr = try self.allocator.create(live_runtime_host_mod.LiveRuntimeHost);
        errdefer self.allocator.destroy(runtime_ptr);

        runtime_ptr.* = try live_runtime_host_mod.LiveRuntimeHost.init(self.allocator, spec);
        // Regression: LiveRuntimeHost test backing contains vtable interfaces
        // that must be rebound after the host is copied into its final storage.
        runtime_ptr.refreshInternalBindings();
        errdefer runtime_ptr.deinit();

        return runtime_ptr;
    }

    fn makeRuntimeKey(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
    ) ![]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("unseal.runtime.host.v1");
        updateBytes(&hasher, sender_user_id);
        updateBytes(&hasher, sender_device_id);
        updateBytes(&hasher, agent_id);

        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        hasher.final(&digest);
        const hex = std.fmt.bytesToHex(digest, .lower);
        return allocator.dupe(u8, hex[0..]);
    }

    fn touchRuntime(self: *RuntimeManager, runtime_key: []const u8) void {
        for (self.runtime_order.items, 0..) |existing_key, index| {
            if (!std.mem.eql(u8, existing_key, runtime_key)) continue;
            if (index + 1 == self.runtime_order.items.len) return;

            const touched_key = existing_key;
            std.mem.copyForwards(
                []const u8,
                self.runtime_order.items[index .. self.runtime_order.items.len - 1],
                self.runtime_order.items[index + 1 ..],
            );
            self.runtime_order.items[self.runtime_order.items.len - 1] = touched_key;
            return;
        }
    }

    fn evictOldestRuntime(self: *RuntimeManager) void {
        const oldest_key = self.runtime_order.orderedRemove(0);
        if (self.runtimes.fetchRemove(oldest_key)) |entry| {
            entry.value.deinit();
            self.allocator.destroy(entry.value);
            self.allocator.free(@constCast(entry.key));
        }
    }

    fn ensureRuntime(
        self: *RuntimeManager,
        runtime_key: []const u8,
        spec: runtime_spec_mod.RuntimeSpec,
    ) !*live_runtime_host_mod.LiveRuntimeHost {
        if (self.runtimes.getPtr(runtime_key)) |runtime_ptr| {
            const reuse_decision = try execution_planner_mod.ExecutionPlanner.decideRuntimeReuse(runtime_ptr.*.spec().*, spec);
            if (reuse_decision == .reuse) {
                self.touchRuntime(runtime_key);
                return runtime_ptr.*;
            }

            const next_runtime = try self.createRuntime(spec);
            errdefer {
                next_runtime.deinit();
                self.allocator.destroy(next_runtime);
            }

            runtime_ptr.*.deinit();
            self.allocator.destroy(runtime_ptr.*);
            runtime_ptr.* = next_runtime;
            self.touchRuntime(runtime_key);
            return next_runtime;
        }

        while (self.runtime_order.items.len >= MAX_CACHED_RUNTIMES) {
            self.evictOldestRuntime();
        }

        const owned_runtime_key = try self.allocator.dupe(u8, runtime_key);
        errdefer self.allocator.free(owned_runtime_key);

        const runtime_ptr = try self.createRuntime(spec);
        errdefer {
            runtime_ptr.deinit();
            self.allocator.destroy(runtime_ptr);
        }

        try self.runtimes.put(self.allocator, owned_runtime_key, runtime_ptr);
        errdefer if (self.runtimes.fetchRemove(owned_runtime_key)) |entry| {
            entry.value.deinit();
            self.allocator.destroy(entry.value);
            self.allocator.free(@constCast(entry.key));
        };
        try self.runtime_order.append(self.allocator, owned_runtime_key);
        return runtime_ptr;
    }

    pub fn warmRuntime(
        self: *RuntimeManager,
        spec: runtime_spec_mod.RuntimeSpec,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
    ) !void {
        try spec.validate();
        // Runtime hosts are replaced in-place when the spec changes. Keep the
        // manager lock for the full warm path so an in-flight execute cannot
        // observe a host that is concurrently deinitialized and swapped out.
        self.mutex.lock();
        defer self.mutex.unlock();

        const runtime_key = try makeRuntimeKey(
            self.allocator,
            sender_user_id,
            sender_device_id,
            agent_id,
        );
        defer self.allocator.free(runtime_key);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_manager phase=warm_begin key={s} sender={s} device={s} agent={s}",
                .{ runtime_key, sender_user_id, sender_device_id, agent_id },
            );
        }
        _ = try self.ensureRuntime(runtime_key, spec);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_manager phase=warm_done key={s}",
                .{runtime_key},
            );
        }
    }

    pub fn executeConversationTurn(
        self: *RuntimeManager,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try spec.validate();
        try request.validate();

        // The returned host pointer stays borrowed from the runtime cache.
        // Hold the manager lock for the entire execution so a concurrent warm
        // cannot replace and free the host underneath this turn.
        self.mutex.lock();
        defer self.mutex.unlock();

        const runtime_key = try makeRuntimeKey(
            self.allocator,
            request.sender_user_id,
            request.sender_device_id,
            request.agent_id,
        );
        defer self.allocator.free(runtime_key);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_manager phase=execute_begin key={s} sender={s} device={s} agent={s} room={s}",
                .{
                    runtime_key,
                    request.sender_user_id,
                    request.sender_device_id,
                    request.agent_id,
                    request.room_id orelse "-",
                },
            );
        }

        const runtime = try self.ensureRuntime(runtime_key, spec);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_manager phase=execute_runtime_ready key={s} runtime_identity={s}",
                .{ runtime_key, runtime.runtimeIdentity() },
            );
        }
        const result = try runtime.executeConversationTurn(request);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_manager phase=execute_done key={s} session_turn_index={d}",
                .{ runtime_key, result.session_turn_index },
            );
        }
        return result;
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
    try testing.expect(std.mem.startsWith(u8, result_b.assistant_output, "local-runtime:"));
}

test "runtime manager key derivation rejects legacy delimiter collisions" {
    const testing = std.testing;

    const key_a = try RuntimeManager.makeRuntimeKey(
        testing.allocator,
        "alice\x1fbob",
        "device-a",
        "agent-a",
    );
    defer testing.allocator.free(key_a);

    const key_b = try RuntimeManager.makeRuntimeKey(
        testing.allocator,
        "alice",
        "bob\x1fdevice-a",
        "agent-a",
    );
    defer testing.allocator.free(key_b);

    try testing.expect(!std.mem.eql(u8, key_a, key_b));
}

test "runtime manager isolates same sender across distinct agent ids" {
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
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-b"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:b"),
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
    try testing.expect(std.mem.startsWith(u8, result_b.assistant_output, "local-runtime:"));
}

test "runtime manager isolates same sender and agent across distinct device ids" {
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
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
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
    try testing.expect(std.mem.startsWith(u8, result_b.assistant_output, "local-runtime:"));
}

test "runtime manager evicts oldest sender runtime when cache limit is exceeded" {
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

    var first_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user00:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-00"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "first sender prompt"),
            },
        },
    };
    defer first_request.deinit(testing.allocator);

    var first_result = try manager.executeConversationTurn(spec, first_request);
    defer first_result.deinit();
    try testing.expectEqual(@as(usize, 1), first_result.session_turn_index);

    var sender_index: usize = 1;
    while (sender_index <= MAX_CACHED_RUNTIMES) : (sender_index += 1) {
        const sender_user_id = try std.fmt.allocPrint(testing.allocator, "@user{d:0>2}:example.com", .{sender_index});
        defer testing.allocator.free(sender_user_id);
        const sender_device_id = try std.fmt.allocPrint(testing.allocator, "device-{d:0>2}", .{sender_index});
        defer testing.allocator.free(sender_device_id);
        const prompt = try std.fmt.allocPrint(testing.allocator, "prompt-{d}", .{sender_index});
        defer testing.allocator.free(prompt);

        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try testing.allocator.dupe(u8, sender_user_id),
            .sender_device_id = try testing.allocator.dupe(u8, sender_device_id),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .conversational_turn,
            .room_id = try testing.allocator.dupe(u8, "!room:a"),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try testing.allocator.dupe(u8, prompt),
                },
            },
        };
        defer request.deinit(testing.allocator);

        var result = try manager.executeConversationTurn(spec, request);
        defer result.deinit();
        try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    }

    var newest_request_again = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user16:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-16"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "newest sender prompt again"),
            },
        },
    };
    defer newest_request_again.deinit(testing.allocator);

    var newest_result_again = try manager.executeConversationTurn(spec, newest_request_again);
    defer newest_result_again.deinit();

    try testing.expectEqual(@as(usize, 2), newest_result_again.session_turn_index);

    var first_request_again = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user00:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-00"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "first sender prompt again"),
            },
        },
    };
    defer first_request_again.deinit(testing.allocator);

    var first_result_again = try manager.executeConversationTurn(spec, first_request_again);
    defer first_result_again.deinit();

    try testing.expectEqual(@as(usize, 1), first_result_again.session_turn_index);
    try testing.expect(std.mem.startsWith(u8, first_result_again.assistant_output, "local-runtime:"));
}

test "runtime manager touch keeps reused runtime from being evicted next" {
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

    var sender_index: usize = 0;
    while (sender_index < MAX_CACHED_RUNTIMES) : (sender_index += 1) {
        const sender_user_id = try std.fmt.allocPrint(testing.allocator, "@user{d:0>2}:example.com", .{sender_index});
        defer testing.allocator.free(sender_user_id);
        const sender_device_id = try std.fmt.allocPrint(testing.allocator, "device-{d:0>2}", .{sender_index});
        defer testing.allocator.free(sender_device_id);
        const prompt = try std.fmt.allocPrint(testing.allocator, "prompt-{d}", .{sender_index});
        defer testing.allocator.free(prompt);

        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try testing.allocator.dupe(u8, sender_user_id),
            .sender_device_id = try testing.allocator.dupe(u8, sender_device_id),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .conversational_turn,
            .room_id = try testing.allocator.dupe(u8, "!room:a"),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try testing.allocator.dupe(u8, prompt),
                },
            },
        };
        defer request.deinit(testing.allocator);

        var result = try manager.executeConversationTurn(spec, request);
        defer result.deinit();
        try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    }

    var touched_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user00:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-00"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "touch-runtime"),
            },
        },
    };
    defer touched_request.deinit(testing.allocator);

    var touched_result = try manager.executeConversationTurn(spec, touched_request);
    defer touched_result.deinit();
    try testing.expectEqual(@as(usize, 2), touched_result.session_turn_index);

    var overflow_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user16:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-16"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "overflow-runtime"),
            },
        },
    };
    defer overflow_request.deinit(testing.allocator);

    var overflow_result = try manager.executeConversationTurn(spec, overflow_request);
    defer overflow_result.deinit();
    try testing.expectEqual(@as(usize, 1), overflow_result.session_turn_index);

    var touched_request_again = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user00:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-00"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "touch-runtime-again"),
            },
        },
    };
    defer touched_request_again.deinit(testing.allocator);

    var touched_result_again = try manager.executeConversationTurn(spec, touched_request_again);
    defer touched_result_again.deinit();
    try testing.expectEqual(@as(usize, 3), touched_result_again.session_turn_index);

    var evicted_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@user01:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-01"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "evicted-runtime"),
            },
        },
    };
    defer evicted_request.deinit(testing.allocator);

    var evicted_result = try manager.executeConversationTurn(spec, evicted_request);
    defer evicted_result.deinit();
    try testing.expectEqual(@as(usize, 1), evicted_result.session_turn_index);
}

test "runtime manager blocks warmRuntime while a turn is executing for the same runtime key" {
    const testing = std.testing;

    var spec_a = runtime_spec_mod.RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key-a"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
    };
    defer spec_a.deinit(testing.allocator);

    var spec_b = runtime_spec_mod.RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "anthropic"),
        .model = try testing.allocator.dupe(u8, "claude-3-7-sonnet"),
        .api_key = try testing.allocator.dupe(u8, "test-key-b"),
        .base_url = try testing.allocator.dupe(u8, "https://api.other.example"),
        .soul = try testing.allocator.dupe(u8, "precise"),
    };
    defer spec_b.deinit(testing.allocator);

    var manager = RuntimeManager.init(testing.allocator);
    defer manager.deinit();

    live_runtime_host_mod.setTestChatDelayNs(75 * std.time.ns_per_ms);
    defer live_runtime_host_mod.setTestChatDelayNs(0);

    const sender_user_id = "@alice:example.com";
    const sender_device_id = "device-a";
    const agent_id = "agent-a";
    const room_id = "!room:a";

    const makeRequest = struct {
        fn build(allocator: std.mem.Allocator, prompt: []const u8) !execution_request_mod.ExecutionRequest {
            return .{
                .sender_user_id = try allocator.dupe(u8, sender_user_id),
                .sender_device_id = try allocator.dupe(u8, sender_device_id),
                .agent_id = try allocator.dupe(u8, agent_id),
                .mode = .conversational_turn,
                .room_id = try allocator.dupe(u8, room_id),
                .thread_id = null,
                .payload = .{
                    .conversational_turn = .{
                        .task_id = null,
                        .prompt = try allocator.dupe(u8, prompt),
                    },
                },
            };
        }
    };

    const RunCtx = struct {
        manager: *RuntimeManager,
        spec: *const runtime_spec_mod.RuntimeSpec,
        allocator: std.mem.Allocator,
        started: *std.atomic.Value(bool),
        failed: *std.atomic.Value(bool),
    };

    var started = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    var run_ctx = RunCtx{
        .manager = &manager,
        .spec = &spec_a,
        .allocator = testing.allocator,
        .started = &started,
        .failed = &failed,
    };

    const exec_handle = try std.Thread.spawn(.{ .stack_size = thread_stacks.SESSION_TURN_STACK_SIZE }, struct {
        fn run(ctx: *RunCtx) void {
            var request = makeRequest.build(ctx.allocator, "blocking-turn") catch {
                ctx.failed.store(true, .release);
                return;
            };
            defer request.deinit(ctx.allocator);

            ctx.started.store(true, .release);
            var result = ctx.manager.executeConversationTurn(ctx.spec.*, request) catch {
                ctx.failed.store(true, .release);
                return;
            };
            defer result.deinit();
        }
    }.run, .{&run_ctx});

    while (!started.load(.acquire)) std.Thread.yield() catch {};
    std.Thread.sleep(5 * std.time.ns_per_ms);

    const warm_start_ms = std_compat.time.milliTimestamp();
    try manager.warmRuntime(spec_b, sender_user_id, sender_device_id, agent_id);
    const warm_elapsed_ms = std_compat.time.milliTimestamp() - warm_start_ms;

    exec_handle.join();

    try testing.expect(!failed.load(.acquire));
    try testing.expect(warm_elapsed_ms >= 50);

    var final_request = try makeRequest.build(testing.allocator, "after-blocking-warm");
    defer final_request.deinit(testing.allocator);

    var final_result = try manager.executeConversationTurn(spec_b, final_request);
    defer final_result.deinit();

    try testing.expect(std.mem.startsWith(u8, final_result.assistant_output, "local-runtime:"));
}
