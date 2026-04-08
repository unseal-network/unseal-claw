# Unseal A2D v1 Protocol Adoption Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the `nullclaw` device runtime conform to the new A2D v1 protocol core so a logged-in device can receive encrypted cloud runtime leases, execute task/tool requests, and send protocol-correct replies without inventing capabilities the runtime does not actually have.

**Architecture:** Keep Matrix `to-device + Olm + Megolm` as the transport/session layer and avoid changing its scope model. Normalize both legacy and v1 A2D payloads in `src/unseal/runtime/a2d_protocol.zig`, enforce envelope/idempotency/lease checks in `src/unseal/runtime/**`, and make `DeviceRuntimeHost` emit explicit `task.*`, `tool.*`, `capability.*`, and `error` replies through `ReplyBridge`.

**Tech Stack:** Zig 0.15.2, Matrix to-device APIs, libolm-backed Olm/Megolm, existing nullclaw runtime/tool system, existing Matrix SQLite store.

---

## Status

- [x] Task 1: Adopt the v1 A2D Envelope and Legacy Normalization
- [x] Task 2: Add Core Reply Messages and Keep Transport Replies Explicit
- [x] Task 3: Add Process-Local Idempotency and Lease Enforcement
- [x] Task 4: Emit Correct Task and Tool Lifecycle Messages
- [x] Task 5: Add Capability Discovery and Context Invalidation
- [~] Task 6: Keep `context.request` Bootstrap Aligned and Run Full Verification
  Code path is updated to v1. Repo-wide verification is currently blocked by unrelated local `src/unseal/ops.zig` compile errors in the working tree.

## File Map

**Modify**
- `src/unseal/runtime/a2d_protocol.zig`
  - Add v1 envelope parsing, legacy normalization, new msgtypes, and outbound serializers.
- `src/unseal/runtime/a2d_entry.zig`
  - Normalize inbound payloads into canonical v1 runtime operations.
- `src/unseal/runtime/device_host.zig`
  - Enforce lease checks, emit accepted/result/error replies, handle capability requests, and replay de-duplicated replies.
- `src/unseal/runtime/lease.zig`
  - Store `lease_id` alongside the existing content hash and runtime credentials.
- `src/unseal/runtime/lease_store.zig`
  - Persist and invalidate `lease_id`-aware runtime leases.
- `src/unseal/runtime/reply_bridge.zig`
  - Add `tool.*`, `task.accepted`, `error`, and `capability.*` send helpers.
- `src/unseal/runtime/send.zig`
  - Emit v1 `context.request` from the device while preserving legacy parse compatibility on receive.
- `src/unseal/runtime/root.zig`
  - Export any new runtime support module.
- `src/unseal/matrix/events.zig`
  - Publish v1 msgtype constants for shared use.
- `src/unseal/runtime/ingress.zig`
  - Keep bootstrap path pointed at the updated `context.request` sender.

**Create**
- `src/unseal/runtime/message_tracker.zig`
  - Process-local idempotency and reply replay for `(agent_id, id)` handling.

**Tests**
- `src/unseal/runtime/a2d_protocol.zig`
- `src/unseal/runtime/reply_bridge.zig`
- `src/unseal/runtime/device_host.zig`
- `src/unseal/runtime/message_tracker.zig`
- `src/unseal/matrix/daemon.zig`
- `src/unseal/runtime/send.zig`

## Task 1: Adopt the v1 A2D Envelope and Legacy Normalization

**Files:**
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/matrix/events.zig`
- Test: `src/unseal/runtime/a2d_protocol.zig`

- [ ] **Step 1: Write failing parser and serializer tests for the v1 envelope**

Add these tests near the existing A2D tests in `src/unseal/runtime/a2d_protocol.zig`:

```zig
test "runtime a2d_protocol parses v1 task.execute envelope" {
    const testing = std.testing;
    const parsed = try parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.execute","id":"a2d-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.task_execute, parsed.msgtype);
    try testing.expectEqualStrings("a2d-1", parsed.id.?);
    try testing.expectEqualStrings("@agent:hs", parsed.agent_id.?);
    try testing.expectEqualStrings("lease-1", parsed.lease_id.?);
}

test "runtime a2d_protocol normalizes legacy task.execute payload" {
    const testing = std.testing;
    const parsed = try parseEnvelope(testing.allocator,
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"hello"}}
    );
    defer parsed.deinit(testing.allocator);

    try testing.expectEqual(A2DMsgtype.task_execute, parsed.msgtype);
    try testing.expect(parsed.id != null);
    try testing.expectEqual(@as(u32, 1), parsed.version);
}

test "runtime a2d_protocol serializes tool.result v1 envelope" {
    const testing = std.testing;
    const json = try serializeToolResult(testing.allocator, .{
        .meta = .{
            .id = "reply-1",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-1",
            .causation_id = "req-1",
            .ts = 1,
            .attempt = 1,
        },
        .call_id = "call-1",
        .status = .completed,
        .output_text = "ok",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("tool.result", parsed.value.object.get("msgtype").?.string);
}
```

- [ ] **Step 2: Run the protocol tests and confirm they fail for missing v1 support**

Run:

```bash
zig test src/unseal/runtime/a2d_protocol.zig
```

Expected:
- FAIL because `ParsedEnvelope` does not yet carry v1 metadata
- FAIL because `serializeToolResult` does not exist

- [ ] **Step 3: Implement the v1 envelope, legacy normalization, and new msgtype constants**

In `src/unseal/runtime/a2d_protocol.zig`, add canonical metadata and parser support:

```zig
pub const MessageMeta = struct {
    id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64,
    reply_to: ?[]u8,
    causation_id: ?[]u8,

    pub fn deinit(self: *MessageMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.agent_id);
        if (self.lease_id) |value| allocator.free(value);
        if (self.reply_to) |value| allocator.free(value);
        if (self.causation_id) |value| allocator.free(value);
    }
};

pub const ParsedEnvelope = struct {
    version: u32,
    msgtype: A2DMsgtype,
    id: ?[]u8,
    agent_id: ?[]u8,
    lease_id: ?[]u8,
    reply_to: ?[]u8,
    causation_id: ?[]u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64,
    content_json: []u8,
    legacy: bool,
    // existing deinit must free all owned slices
};

pub const A2DMsgtype = enum {
    unknown,
    context_request,
    context_assign,
    context_invalidate,
    task_execute,
    task_accepted,
    task_progress,
    task_result,
    task_cancel,
    tool_execute,
    tool_accepted,
    tool_progress,
    tool_output,
    tool_result,
    tool_cancel,
    capability_list,
    capability_list_result,
    capability_describe,
    capability_describe_result,
    error,
};
```

Also update `src/unseal/matrix/events.zig` to publish the same v1 msgtype strings:

```zig
pub const A2D_MSGTYPE_CONTEXT_INVALIDATE = "context.invalidate";
pub const A2D_MSGTYPE_TASK_ACCEPTED = "task.accepted";
pub const A2D_MSGTYPE_TASK_CANCEL = "task.cancel";
pub const A2D_MSGTYPE_TOOL_ACCEPTED = "tool.accepted";
pub const A2D_MSGTYPE_TOOL_PROGRESS = "tool.progress";
pub const A2D_MSGTYPE_TOOL_OUTPUT = "tool.output";
pub const A2D_MSGTYPE_TOOL_RESULT = "tool.result";
pub const A2D_MSGTYPE_TOOL_CANCEL = "tool.cancel";
pub const A2D_MSGTYPE_CAPABILITY_LIST = "capability.list";
pub const A2D_MSGTYPE_CAPABILITY_LIST_RESULT = "capability.list.result";
pub const A2D_MSGTYPE_CAPABILITY_DESCRIBE = "capability.describe";
pub const A2D_MSGTYPE_CAPABILITY_DESCRIBE_RESULT = "capability.describe.result";
pub const A2D_MSGTYPE_ERROR = "error";
```

Normalization rules to implement in `parseEnvelope(...)`:
- If `v == 1`, require the new envelope shape.
- If `v` is absent, parse legacy shape and synthesize:
  - `version = 1`
  - `id = content hash`
  - `attempt = 1`
  - `ts = 0` for synthetic legacy messages
  - `legacy = true`
- Accept legacy aliases: `taskId`, `callId`, `toolName`, `agentId`, `apiKey`, `baseUrl`.

- [ ] **Step 4: Re-run the protocol tests**

Run:

```bash
zig test src/unseal/runtime/a2d_protocol.zig
```

Expected:
- PASS for new v1 envelope tests
- PASS for legacy normalization tests
- PASS for existing task/context serialization tests

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/matrix/events.zig
git commit -m "feat(unseal): adopt a2d v1 envelope surface"
```

## Task 2: Add Core Reply Messages and Keep Transport Replies Explicit

**Files:**
- Modify: `src/unseal/runtime/reply_bridge.zig`
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Test: `src/unseal/runtime/reply_bridge.zig`

- [ ] **Step 1: Write failing tests for `task.accepted`, `tool.accepted`, `tool.result`, and `error`**

Append these tests to `src/unseal/runtime/reply_bridge.zig`:

```zig
test "ReplyBridge serializes task.accepted with explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendTaskAccepted(.{ .user_id = "@alice:hs", .device_id = "DEV" }, .{
        .meta = .{
            .id = "reply-1",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-1",
            .causation_id = "req-1",
            .ts = 1,
            .attempt = 1,
        },
        .task_id = "task-1",
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("task.accepted", parsed.value.object.get("msgtype").?.string);
}

test "ReplyBridge serializes tool.result with full final output" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendToolResult(.{ .user_id = "@alice:hs", .device_id = "DEV" }, .{
        .meta = .{
            .id = "reply-2",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-2",
            .causation_id = "req-2",
            .ts = 1,
            .attempt = 1,
        },
        .call_id = "call-1",
        .status = .completed,
        .output_text = "pwd output",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("tool.result", parsed.value.object.get("msgtype").?.string);
}
```

- [ ] **Step 2: Run the targeted bridge tests**

Run:

```bash
zig test src/unseal/runtime/reply_bridge.zig
```

Expected:
- FAIL because the new send helpers and serializers do not exist yet

- [ ] **Step 3: Implement the missing serializers and bridge methods**

In `src/unseal/runtime/a2d_protocol.zig`, add content structs and serializers:

```zig
pub const MessageMetaView = struct {
    id: []const u8,
    agent_id: []const u8,
    lease_id: ?[]const u8,
    reply_to: ?[]const u8,
    causation_id: ?[]const u8,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64 = null,
};

pub const TaskAcceptedContent = struct {
    meta: MessageMetaView,
    task_id: []const u8,
};

pub const ToolAcceptedContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
};

pub const ToolResultContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
    status: ToolTerminalStatus,
    output_text: ?[]const u8,
    structured_output: ?[]const u8,
    error_code: ?[]const u8,
    error_message: ?[]const u8,
};

pub const ErrorContent = struct {
    meta: MessageMetaView,
    code: []const u8,
    message: []const u8,
    retryable: bool,
    related_id: ?[]const u8,
    details_json: ?[]const u8,
};
```

In `src/unseal/runtime/reply_bridge.zig`, add:

```zig
pub fn sendTaskAccepted(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.TaskAcceptedContent) !void {
    const message_json = try a2d_protocol_mod.serializeTaskAccepted(self.allocator, content);
    defer self.allocator.free(message_json);
    try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
}

pub fn sendToolAccepted(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolAcceptedContent) !void {
    const message_json = try a2d_protocol_mod.serializeToolAccepted(self.allocator, content);
    defer self.allocator.free(message_json);
    try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
}

pub fn sendToolResult(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolResultContent) !void {
    const message_json = try a2d_protocol_mod.serializeToolResult(self.allocator, content);
    defer self.allocator.free(message_json);
    try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
}

pub fn sendError(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ErrorContent) !void {
    const message_json = try a2d_protocol_mod.serializeError(self.allocator, content);
    defer self.allocator.free(message_json);
    try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
}
```

- [ ] **Step 4: Re-run the bridge tests**

Run:

```bash
zig test src/unseal/runtime/reply_bridge.zig
```

Expected:
- PASS for existing `task.result` and `task.progress`
- PASS for new `task.accepted`, `tool.result`, and `error` tests

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/reply_bridge.zig
git commit -m "feat(unseal): add a2d v1 reply message serializers"
```

## Task 3: Add Process-Local Idempotency and Lease Enforcement

**Files:**
- Create: `src/unseal/runtime/message_tracker.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/lease.zig`
- Modify: `src/unseal/runtime/lease_store.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/message_tracker.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] **Step 1: Write failing tests for duplicate suppression and lease mismatch**

Create `src/unseal/runtime/message_tracker.zig` with these tests first:

```zig
const std = @import("std");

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
```

Add a host-side test in `src/unseal/runtime/device_host.zig`:

```zig
test "DeviceRuntimeHost rejects execution lease mismatch with protocol error" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    const reply = try fixture.handleTaskExecuteWithLease("lease-other");

    try testing.expectEqualStrings("error", reply.msgtype);
    try testing.expectEqualStrings("lease_mismatch", reply.error_code.?);
}
```

- [ ] **Step 2: Run the new tracker/host tests**

Run:

```bash
zig test src/unseal/runtime/message_tracker.zig
zig test src/unseal/runtime/root.zig --test-filter "lease mismatch"
```

Expected:
- FAIL because `MessageTracker` does not exist
- FAIL because `DeviceRuntimeHost` does not yet enforce `lease_id`

- [ ] **Step 3: Implement `MessageTracker` and thread it through the host**

Create `src/unseal/runtime/message_tracker.zig`:

```zig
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
};
```

Update `src/unseal/runtime/lease.zig` so lease ids become first-class stored data:

```zig
pub const RuntimeLeaseRecord = struct {
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    agent_id: []const u8,
    lease_id: []const u8,
    provider: []const u8,
    model: []const u8,
    api_key: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
    sts: ?[]const u8,
    assigned_at_ms: i64,
    expires_at_ms: i64,
    content_hash: []const u8,
};

pub const RuntimeLease = struct {
    sender_user_id: []u8,
    sender_device_id: []u8,
    agent_id: []u8,
    lease_id: []u8,
    provider: []u8,
    model: []u8,
    api_key: []u8,
    base_url: ?[]u8,
    soul: ?[]u8,
    sts: ?[]u8,
    assigned_at_ms: i64,
    expires_at_ms: i64,
    content_hash: []u8,
};
```

Thread the new field through `deinit`, `clone`, `toRecord`, and `fromRecord`, then update `src/unseal/runtime/lease_store.zig` so `save`, `load`, and `invalidate` round-trip `lease_id`.

Then wire it into `DeviceRuntimeHost`:

```zig
message_tracker: message_tracker_mod.MessageTracker,

host.* = .{
    .allocator = allocator,
    .matrix_client = matrix_client,
    .key_manager = key_manager,
    .local_user_id = owned_local_user_id,
    .workspace_dir = owned_workspace_dir,
    .lease_store = lease_store,
    .entry = undefined,
    .executor = executor_mod.Executor.init(allocator),
    .message_tracker = message_tracker_mod.MessageTracker.init(allocator),
    .agent_memory_cache = .empty,
    .room_memory_cache = .empty,
    .room_memory_order = .empty,
    .txn_counter = 0,
};
```

Use it before execution:

```zig
if (self.message_tracker.lookup(agent_id, message_id)) |replay| {
    return try self.replayTrackedReply(target, replay);
}
try self.message_tracker.recordAccepted(agent_id, message_id);
```

Lease enforcement in the canonical handlers:

```zig
if (meta.lease_id) |lease_id| {
    if (!std.mem.eql(u8, active_lease.lease_id, lease_id)) {
        try reply_bridge.sendError(target, buildLeaseMismatchError(meta, lease_id));
        return;
    }
}
```

- [ ] **Step 4: Re-run the tracker and host tests**

Run:

```bash
zig test src/unseal/runtime/message_tracker.zig
zig test src/unseal/runtime/root.zig --test-filter "lease mismatch"
```

Expected:
- PASS for message replay tests
- PASS for lease mismatch error emission

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/message_tracker.zig src/unseal/runtime/device_host.zig src/unseal/runtime/lease.zig src/unseal/runtime/lease_store.zig src/unseal/runtime/root.zig
git commit -m "feat(unseal): enforce a2d idempotency and lease checks"
```

## Task 4: Emit Correct Task and Tool Lifecycle Messages

**Files:**
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/tool_executor.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] **Step 1: Write failing host tests for explicit task/tool lifecycle messages**

Add these tests in `src/unseal/runtime/device_host.zig`:

```zig
test "DeviceRuntimeHost emits task.accepted before task.result" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-1");
    try fixture.handleTaskExecute("task-1", "hello");

    try testing.expectEqualStrings("task.accepted", fixture.sent_messages.items[0].msgtype);
    try testing.expectEqualStrings("task.result", fixture.sent_messages.items[1].msgtype);
}

test "DeviceRuntimeHost emits tool.accepted and tool.result instead of task.result" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-1");
    try fixture.handleToolExecute("call-1", "echo", "{\"message\":\"hello\"}");

    try testing.expectEqualStrings("tool.accepted", fixture.sent_messages.items[0].msgtype);
    try testing.expectEqualStrings("tool.result", fixture.sent_messages.items[1].msgtype);
}
```

- [ ] **Step 2: Run the host lifecycle tests**

Run:

```bash
zig test src/unseal/runtime/root.zig --test-filter "DeviceRuntimeHost emits"
```

Expected:
- FAIL because task execution does not currently emit `task.accepted`
- FAIL because tool execution still replies through `task.result`

- [ ] **Step 3: Update the host to emit lifecycle replies in the correct order**

In `src/unseal/runtime/device_host.zig`, send `task.accepted` before running the local agent:

```zig
try reply_bridge.sendTaskAccepted(target, .{
    .meta = accepted_meta,
    .task_id = task_id,
});

var result = try self.executor.executeConversationTurn(
    enriched.runtime_spec,
    enriched.execution_request,
);

try reply_bridge.sendTaskResult(target, .{
    .meta = result_meta,
    .task_id = task_id,
    .status = if (result.success) .completed else .failed,
    .message = result.output,
    .err = null,
});
```

For tool execution, stop reusing `task.result`:

```zig
try reply_bridge.sendToolAccepted(target, .{
    .meta = accepted_meta,
    .call_id = tool_call_id,
});

var tool_result = try self.executor.executeDelegatedTask(
    tools_mod,
    execution.runtime_spec,
    execution.execution_request,
    tools,
);
defer tool_result.deinit();

try reply_bridge.sendToolResult(target, .{
    .meta = result_meta,
    .call_id = tool_result.tool_call_id.?,
    .status = if (tool_result.success) .completed else .failed,
    .output_text = tool_result.output,
    .structured_output = null,
    .error_code = null,
    .error_message = if (tool_result.success) null else tool_result.output,
});
```

Do not add streaming tool output yet. Keep `tool.progress` and `tool.output` unsupported until a tool truly produces them.

- [ ] **Step 4: Re-run the host lifecycle tests**

Run:

```bash
zig test src/unseal/runtime/root.zig --test-filter "DeviceRuntimeHost emits"
zig test src/unseal/runtime/tool_executor.zig
```

Expected:
- PASS for task lifecycle ordering
- PASS for tool lifecycle ordering
- PASS for existing tool executor tests

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/device_host.zig src/unseal/runtime/tool_executor.zig
git commit -m "feat(unseal): emit explicit a2d task and tool lifecycle replies"
```

## Task 5: Add Capability Discovery and Context Invalidation

**Files:**
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/tools/root.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] **Step 1: Write failing tests for `capability.list` and `context.invalidate`**

Add these tests in `src/unseal/runtime/device_host.zig`:

```zig
test "DeviceRuntimeHost replies to capability.list with direct-callable tools" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleCapabilityList();
    try testing.expectEqualStrings("capability.list.result", fixture.sent_messages.items[0].msgtype);
    try testing.expect(std.mem.indexOf(u8, fixture.sent_messages.items[0].json, "\"name\":\"shell\"") != null);
}

test "DeviceRuntimeHost replies to capability.describe for a known tool" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleCapabilityDescribe("shell");
    try testing.expectEqualStrings("capability.describe.result", fixture.sent_messages.items[0].msgtype);
    try testing.expect(std.mem.indexOf(u8, fixture.sent_messages.items[0].json, "\"direct_callable\":true") != null);
}

test "DeviceRuntimeHost invalidates active lease on context.invalidate" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-1");
    try fixture.handleContextInvalidate("lease-1");

    try testing.expectEqual(@as(usize, 0), fixture.active_lease_count());
}
```

- [ ] **Step 2: Run the capability/invalidate tests**

Run:

```bash
zig test src/unseal/runtime/root.zig --test-filter "capability.list"
zig test src/unseal/runtime/root.zig --test-filter "context.invalidate"
```

Expected:
- FAIL because neither path is currently implemented

- [ ] **Step 3: Implement capability handlers and lease invalidation**

In `src/unseal/runtime/device_host.zig`, add capability handling from existing tool registry:

```zig
fn handleCapabilityList(self: *DeviceRuntimeHost, target: ReplyTarget, meta: a2d_protocol_mod.MessageMetaView) !void {
    const tools = tools_mod.allTools(self.allocator, .{
        .workspace_dir = self.workspace_dir,
    });
    defer tools_mod.deinitTools(self.allocator, tools);

    try self.reply_bridge.sendCapabilityListResult(target, .{
        .meta = meta,
        .capabilities = tools,
    });
}

fn handleCapabilityDescribe(self: *DeviceRuntimeHost, target: ReplyTarget, meta: a2d_protocol_mod.MessageMetaView, name: []const u8) !void {
    try self.reply_bridge.sendCapabilityDescribeResult(
        target,
        try buildCapabilityDescribeResult(self.allocator, meta, name),
    );
}
```

For `context.invalidate`, add a narrow lease-store API and call it:

```zig
pub fn invalidate(self: *LeaseStore, key: lease_mod.RuntimeLeaseKey) !void {
    const path = try self.pathForKey(self.allocator, key);
    defer self.allocator.free(path);
    std.fs.cwd().deleteFile(path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}
```

In the host:

```zig
try self.lease_store.invalidate(.{
    .sender_user_id = sender.sender_user_id,
    .sender_device_id = sender.sender_device_id,
    .agent_id = agent_id,
});
```

- [ ] **Step 4: Re-run the capability/invalidate tests**

Run:

```bash
zig test src/unseal/runtime/root.zig --test-filter "capability.list"
zig test src/unseal/runtime/root.zig --test-filter "context.invalidate"
```

Expected:
- PASS for capability reply
- PASS for lease invalidation

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/device_host.zig src/unseal/runtime/reply_bridge.zig src/tools/root.zig
git commit -m "feat(unseal): add a2d capability discovery and lease invalidation"
```

## Task 6: Keep `context.request` Bootstrap Aligned and Run Full Verification

**Files:**
- Modify: `src/unseal/runtime/send.zig`
- Modify: `src/unseal/runtime/ingress.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Test: `src/unseal/runtime/send.zig`
- Test: `src/unseal/matrix/daemon.zig`

- [ ] **Step 1: Write failing tests for v1 `context.request` send path and encrypted A2D decrypt path**

In `src/unseal/runtime/send.zig`, add:

```zig
test "sendContextRequest emits v1 envelope over io.unseal.a2d" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(allocator, "https://hs.example", "token", "DEVICE", captureTransport);
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(allocator, &store, &matrix, "DEVICE", "hs.example");
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    try sendContextRequest(allocator, &key_manager, "@local:hs.example", "@agent:hs.example", "startup");
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "\"msgtype\":\"context.request\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "\"v\":1") != null);
}
```

In `src/unseal/matrix/daemon.zig`, add a regression that encrypted A2D still dispatches decrypted business JSON and not transport internals.

- [ ] **Step 2: Run the targeted send/daemon tests**

Run:

```bash
zig test src/unseal/runtime/send.zig
zig test src/unseal/matrix/daemon.zig --test-filter "A2D"
```

Expected:
- FAIL because `sendContextRequest` still serializes the old flat format

- [ ] **Step 3: Switch bootstrap sending to v1 while preserving receive compatibility**

In `src/unseal/runtime/send.zig`, stop importing the legacy serializer:

```zig
const a2d_mod = @import("a2d_protocol.zig");
```

Then emit a v1 request:

```zig
const content_json = try a2d_mod.serializeContextRequest(testing.allocator, .{
    .meta = .{
        .id = txn_id,
        .agent_id = target_user_id,
        .lease_id = null,
        .reply_to = null,
        .causation_id = null,
        .ts = std.time.milliTimestamp(),
        .attempt = 1,
    },
    .reason = reason,
    .known_lease_id = null,
});
```

Do not remove legacy receive support from `a2d_protocol.zig`.

- [ ] **Step 4: Run full verification**

Run:

```bash
zig test src/unseal/runtime/send.zig
zig test src/unseal/matrix/daemon.zig --test-filter "A2D"
zig build test --summary all
zig build -Doptimize=ReleaseSmall
```

Expected:
- PASS for send path tests
- PASS for daemon encrypted A2D tests
- PASS for full test suite
- PASS for release build

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/send.zig src/unseal/runtime/ingress.zig src/unseal/matrix/daemon.zig
git commit -m "feat(unseal): bootstrap a2d v1 requests and verify runtime compliance"
```

## Coverage Check

This plan covers the current A2D v1 spec requirements relevant to `nullclaw`:

- encrypted A2D transport continues to use standard Olm + Megolm flow
- v1 envelope plus legacy compatibility
- `context.request`
- `context.assign`
- `context.invalidate`
- `task.execute`
- `task.accepted`
- `task.progress`
- `task.result`
- `task.cancel` parsing surface
- `tool.execute`
- `tool.accepted`
- `tool.result`
- `capability.list`
- `capability.list.result`
- `capability.describe`
- `capability.describe.result`
- protocol `error`
- process-local idempotency and reply replay

Explicitly not added in this plan:

- persistent cross-restart idempotency store
- `tool.output` streaming transport
- `tool.cancel` execution if the underlying tool cannot be interrupted
- D2D protocol work
- skill body transfer over A2D

Those should be separate follow-up changes once the core v1 device conformance is merged and working.
