# Unseal A2D Three-Layer Runtime Refactor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove `src/unseal/channel.zig` from the production A2D path and rebuild the runtime flow as three clean layers: Matrix transport, A2D protocol, and runtime business.

**Architecture:** Keep Matrix `/sync`, to-device, verified sender, and `Olm/Megolm` in the transport layer under `src/unseal/matrix/**` and `src/unseal/crypto/**`. Move all A2D parsing, normalization, envelope serialization, and replay handling into a dedicated protocol package under `src/unseal/a2d/**`. Make the runtime business layer accept typed A2D commands and return typed business events, with no raw JSON parsing or Matrix transport logic in `src/unseal/runtime/**`.

**Tech Stack:** Zig 0.15.2, Matrix to-device APIs, libolm-backed Olm/Megolm, existing nullclaw runtime/tool system, existing Matrix SQLite store.

---

## Status

- [x] Task 1: Introduce a dedicated A2D protocol package
- [x] Task 2: Move envelope, reply, and replay logic into the protocol layer
- [x] Task 3: Make `DeviceRuntimeHost` a pure business host
- [ ] Task 4: Rewire ingress to use protocol ingress directly
- [ ] Task 5: Delete `src/unseal/channel.zig` from the production path and clean exports
- [ ] Task 6: Run full verification and update runtime docs

## File Map

**Create**
- `src/unseal/a2d/root.zig`
  - Protocol package export surface for direct tests and root-module wiring.
- `src/unseal/a2d/types.zig`
  - Canonical typed commands and typed business events shared between protocol and business layers.
- `src/unseal/a2d/envelope.zig`
  - v1/legacy A2D envelope parsing, normalization, and outbound envelope serialization.
- `src/unseal/a2d/reply.zig`
  - A2D reply/event serializers for `task.*`, `tool.*`, `capability.*`, and `error`.
- `src/unseal/a2d/replay.zig`
  - Process-local replay/idempotency tracker for `(sender_user_id, sender_device_id, agent_id, message_id)`.
- `src/unseal/a2d/ingress.zig`
  - Protocol-layer event handler that accepts verified plaintext A2D messages and dispatches typed commands into the business layer.
- `src/unseal/a2d/sender.zig`
  - Protocol-layer outbound sender for `context.request` and protocol replies over Matrix to-device with existing `KeyManager`.

**Modify**
- `src/root.zig`
  - Export the new `unseal_a2d` module.
- `src/unseal/runtime/root.zig`
  - Re-export the new protocol layer where tests/runtime code need it; remove stale exports that only make sense inside runtime.
- `src/unseal/runtime/device_host.zig`
  - Stop parsing raw A2D JSON; accept typed protocol commands and return typed business events.
- `src/unseal/runtime/ingress.zig`
  - Stop constructing `UnsealChannel`; construct the protocol ingress + business host and register the protocol ingress with `MatrixDaemon`.
- `src/unseal/matrix/daemon.zig`
  - Keep transport responsibilities only; register the new protocol ingress handler in tests and production wiring.
- `src/unseal/matrix/events.zig`
  - Keep event-type constants only; stop defining A2D business structs here.
- `src/unseal/runtime/lease_store.zig`
  - Keep lease storage pure business; adjust tests/helpers only if needed after host API changes.
- `src/unseal/runtime/reply_bridge.zig`
  - Shrink into a business helper or remove if its remaining responsibilities move fully into `src/unseal/a2d/reply.zig`.
- `src/unseal/runtime/message_tracker.zig`
  - Remove or convert into a compatibility shim after `src/unseal/a2d/replay.zig` is introduced.
- `src/unseal/runtime/a2d_protocol.zig`
  - Remove or convert into a compatibility shim after `src/unseal/a2d/envelope.zig` lands.
- `src/unseal/runtime/a2d_entry.zig`
  - Remove or convert into a thin adapter during migration, then delete once `src/unseal/a2d/ingress.zig` fully replaces it.

**Delete**
- `src/unseal/channel.zig`
  - Production A2D path removal after ingress/runtime bootstrap no longer reference it.

**Tests**
- `src/unseal/a2d/root.zig`
- `src/unseal/a2d/types.zig`
- `src/unseal/a2d/envelope.zig`
- `src/unseal/a2d/reply.zig`
- `src/unseal/a2d/replay.zig`
- `src/unseal/a2d/ingress.zig`
- `src/unseal/runtime/device_host.zig`
- `src/unseal/runtime/ingress.zig`
- `src/unseal/matrix/daemon.zig`

## Task 1: Introduce a dedicated A2D protocol package

**Files:**
- Create: `src/unseal/a2d/root.zig`
- Create: `src/unseal/a2d/types.zig`
- Modify: `src/root.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/a2d/types.zig`

- [ ] **Step 1: Write failing tests for typed command/event ownership**

Add these tests to `src/unseal/a2d/types.zig`:

```zig
const std = @import("std");

test "A2D task execute command owns nested strings" {
    const testing = std.testing;

    var cmd = try A2DCommand.initTaskExecute(testing.allocator, .{
        .message_id = "msg-1",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .sender_user_id = "@agent:hs",
        .sender_device_id = "BOT_AGENT",
        .task_id = "task-1",
        .prompt = "hello",
        .room_id = "!room:hs",
        .thread_id = "$thread",
    });
    defer cmd.deinit(testing.allocator);

    try testing.expectEqual(.task_execute, cmd.kind);
    try testing.expectEqualStrings("task-1", cmd.payload.task_execute.task_id.?);
    try testing.expectEqualStrings("hello", cmd.payload.task_execute.prompt);
}

test "A2D business event owns task result payload" {
    const testing = std.testing;

    var event = try BusinessEvent.initTaskResult(testing.allocator, .{
        .message_id = "reply-1",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .reply_to = "msg-1",
        .causation_id = "msg-1",
        .task_id = "task-1",
        .status = .completed,
        .output_text = "done",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer event.deinit(testing.allocator);

    try testing.expectEqual(.task_result, event.kind);
    try testing.expectEqualStrings("done", event.payload.task_result.output_text.?);
}
```

- [ ] **Step 2: Run the new protocol type tests and confirm they fail**

Run:

```bash
zig test src/unseal/a2d/types.zig
```

Expected:
- FAIL because `src/unseal/a2d/types.zig` does not exist yet

- [ ] **Step 3: Create the typed command/event model**

Create `src/unseal/a2d/types.zig` with the canonical shared types:

```zig
const std = @import("std");

pub const CommandKind = enum {
    context_request,
    context_assign,
    context_invalidate,
    task_execute,
    task_cancel,
    tool_execute,
    capability_list,
    capability_describe,
};

pub const EventKind = enum {
    context_request_needed,
    task_accepted,
    task_progress,
    task_result,
    tool_accepted,
    tool_progress,
    tool_output,
    tool_result,
    capability_list_result,
    capability_describe_result,
    protocol_error,
};

pub const CommandMeta = struct {
    message_id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8,
    sender_user_id: []u8,
    sender_device_id: []u8,
    attempt: u32,
    ts: i64,
    deadline_ms: ?i64,

    pub fn deinit(self: *CommandMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.message_id);
        allocator.free(self.agent_id);
        if (self.lease_id) |value| allocator.free(value);
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
    }
};

pub const EventMeta = struct {
    message_id: []u8,
    agent_id: []u8,
    lease_id: ?[]u8,
    reply_to: ?[]u8,
    causation_id: ?[]u8,
    attempt: u32,
    ts: i64,
    deadline_ms: ?i64,

    pub fn deinit(self: *EventMeta, allocator: std.mem.Allocator) void {
        allocator.free(self.message_id);
        allocator.free(self.agent_id);
        if (self.lease_id) |value| allocator.free(value);
        if (self.reply_to) |value| allocator.free(value);
        if (self.causation_id) |value| allocator.free(value);
    }
};

pub const A2DCommand = struct {
    kind: CommandKind,
    meta: CommandMeta,
    payload: union(CommandKind) {
        context_request: struct { reason: []u8, known_lease_id: ?[]u8 },
        context_assign: struct { content_json: []u8 },
        context_invalidate: struct { lease_id: []u8, reason: ?[]u8 },
        task_execute: struct { task_id: ?[]u8, prompt: []u8, room_id: ?[]u8, thread_id: ?[]u8 },
        task_cancel: struct { task_id: []u8, reason: ?[]u8 },
        tool_execute: struct { call_id: []u8, tool_name: []u8, arguments_json: []u8 },
        capability_list: struct { include_tools: bool, include_skills: bool, include_device_caps: bool },
        capability_describe: struct { name: []u8 },
    },

    pub fn deinit(self: *A2DCommand, allocator: std.mem.Allocator) void {
        self.meta.deinit(allocator);
        switch (self.payload) {
            .context_request => |value| {
                allocator.free(value.reason);
                if (value.known_lease_id) |id| allocator.free(id);
            },
            .context_assign => |value| allocator.free(value.content_json),
            .context_invalidate => |value| {
                allocator.free(value.lease_id);
                if (value.reason) |reason| allocator.free(reason);
            },
            .task_execute => |value| {
                if (value.task_id) |task_id| allocator.free(task_id);
                allocator.free(value.prompt);
                if (value.room_id) |room_id| allocator.free(room_id);
                if (value.thread_id) |thread_id| allocator.free(thread_id);
            },
            .task_cancel => |value| {
                allocator.free(value.task_id);
                if (value.reason) |reason| allocator.free(reason);
            },
            .tool_execute => |value| {
                allocator.free(value.call_id);
                allocator.free(value.tool_name);
                allocator.free(value.arguments_json);
            },
            .capability_list => {},
            .capability_describe => |value| allocator.free(value.name),
        }
    }
};
```

Create `src/unseal/a2d/root.zig`:

```zig
pub const types = @import("types.zig");
pub const envelope = @import("envelope.zig");
pub const reply = @import("reply.zig");
pub const replay = @import("replay.zig");
pub const ingress = @import("ingress.zig");
pub const sender = @import("sender.zig");

test {
    _ = @import("types.zig");
}
```

Export the package:

```zig
// src/root.zig
pub const unseal_a2d = @import("unseal/a2d/root.zig");

// src/unseal/runtime/root.zig
pub const a2d = @import("../a2d/root.zig");
```

- [ ] **Step 4: Re-run the protocol type tests**

Run:

```bash
zig test src/unseal/a2d/types.zig
```

Expected:
- PASS for the new ownership tests

- [ ] **Step 5: Commit**

```bash
git add src/root.zig src/unseal/runtime/root.zig src/unseal/a2d/root.zig src/unseal/a2d/types.zig
git commit -m "refactor(unseal): add dedicated a2d protocol package"
```

## Task 2: Move envelope, reply, and replay logic into the protocol layer

**Files:**
- Create: `src/unseal/a2d/envelope.zig`
- Create: `src/unseal/a2d/reply.zig`
- Create: `src/unseal/a2d/replay.zig`
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/runtime/reply_bridge.zig`
- Modify: `src/unseal/runtime/message_tracker.zig`
- Test: `src/unseal/a2d/envelope.zig`
- Test: `src/unseal/a2d/reply.zig`
- Test: `src/unseal/a2d/replay.zig`

- [ ] **Step 1: Write failing protocol-layer tests**

Create tests in `src/unseal/a2d/envelope.zig`:

```zig
const std = @import("std");
const types = @import("types.zig");

test "A2D envelope parses v1 task.execute into typed command" {
    const testing = std.testing;
    var command = try parseCommand(testing.allocator, "@agent:hs", "BOT_AGENT",
        \\{"v":1,"msgtype":"task.execute","id":"msg-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    );
    defer command.deinit(testing.allocator);

    try testing.expectEqual(.task_execute, command.kind);
    try testing.expectEqualStrings("hello", command.payload.task_execute.prompt);
}

test "A2D envelope normalizes legacy context.assign" {
    const testing = std.testing;
    var command = try parseCommand(testing.allocator, "@agent:hs", "BOT_AGENT",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"@agent:hs","provider":"anthropic","model":"claude-opus-4-6","apiKey":"sk-live"},"expires_at":4102444800000}}
    );
    defer command.deinit(testing.allocator);

    try testing.expectEqual(.context_assign, command.kind);
    try testing.expectEqual(@as(u32, 1), command.meta.attempt);
}
```

Create tests in `src/unseal/a2d/reply.zig`:

```zig
test "A2D reply serializes task.result envelope" {
    const testing = std.testing;
    var event = try types.BusinessEvent.initTaskResult(testing.allocator, .{
        .message_id = "reply-1",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .reply_to = "msg-1",
        .causation_id = "msg-1",
        .task_id = "task-1",
        .status = .completed,
        .output_text = "done",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer event.deinit(testing.allocator);

    const json = try serializeEvent(testing.allocator, event);
    defer testing.allocator.free(json);

    try testing.expect(std.mem.indexOf(u8, json, "\"msgtype\":\"task.result\"") != null);
}
```

Create tests in `src/unseal/a2d/replay.zig`:

```zig
test "ReplayTracker replays terminal result for duplicate tool request" {
    const testing = std.testing;
    var tracker = ReplayTracker.init(testing.allocator);
    defer tracker.deinit();

    try tracker.recordTerminal("@agent:hs", "BOT_AGENT", "@agent:hs", "msg-1", "{\"msgtype\":\"tool.result\"}");
    const replay = tracker.lookup("@agent:hs", "BOT_AGENT", "@agent:hs", "msg-1") orelse return error.MissingReplay;
    try testing.expectEqual(.terminal_reply, replay.state);
}
```

- [ ] **Step 2: Run the new protocol tests and confirm they fail**

Run:

```bash
zig test src/unseal/a2d/envelope.zig
zig test src/unseal/a2d/reply.zig
zig test src/unseal/a2d/replay.zig
```

Expected:
- FAIL because the new files do not exist yet

- [ ] **Step 3: Implement the protocol-layer modules and temporary runtime shims**

Create `src/unseal/a2d/envelope.zig` with the parser/normalizer API:

```zig
const std = @import("std");
const types = @import("types.zig");
const legacy = @import("../runtime/a2d_protocol.zig");

pub fn parseCommand(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    content_json: []const u8,
) !types.A2DCommand {
    const envelope = try legacy.parseEnvelope(allocator, content_json);
    defer envelope.deinit(allocator);

    return switch (envelope.msgtype) {
        .context_request => types.A2DCommand.initContextRequest(allocator, sender_user_id, sender_device_id, envelope),
        .context_assign => types.A2DCommand.initContextAssign(allocator, sender_user_id, sender_device_id, envelope),
        .context_invalidate => types.A2DCommand.initContextInvalidate(allocator, sender_user_id, sender_device_id, envelope),
        .task_execute => types.A2DCommand.initTaskExecuteFromEnvelope(allocator, sender_user_id, sender_device_id, envelope),
        .task_cancel => types.A2DCommand.initTaskCancelFromEnvelope(allocator, sender_user_id, sender_device_id, envelope),
        .tool_execute => types.A2DCommand.initToolExecuteFromEnvelope(allocator, sender_user_id, sender_device_id, envelope),
        .capability_list => types.A2DCommand.initCapabilityListFromEnvelope(allocator, sender_user_id, sender_device_id, envelope),
        .capability_describe => types.A2DCommand.initCapabilityDescribeFromEnvelope(allocator, sender_user_id, sender_device_id, envelope),
        else => error.UnsupportedA2DMsgtype,
    };
}
```

Create `src/unseal/a2d/reply.zig`:

```zig
const std = @import("std");
const protocol = @import("../runtime/a2d_protocol.zig");
const types = @import("types.zig");

pub fn serializeEvent(allocator: std.mem.Allocator, event: types.BusinessEvent) ![]u8 {
    return switch (event.kind) {
        .task_accepted => protocol.serializeTaskAccepted(allocator, event.payload.task_accepted),
        .task_progress => protocol.serializeTaskProgress(allocator, event.payload.task_progress),
        .task_result => protocol.serializeTaskResult(allocator, event.payload.task_result),
        .tool_accepted => protocol.serializeToolAccepted(allocator, event.payload.tool_accepted),
        .tool_progress => protocol.serializeToolProgress(allocator, event.payload.tool_progress),
        .tool_output => protocol.serializeToolOutput(allocator, event.payload.tool_output),
        .tool_result => protocol.serializeToolResult(allocator, event.payload.tool_result),
        .capability_list_result => protocol.serializeCapabilityListResult(allocator, event.payload.capability_list_result),
        .capability_describe_result => protocol.serializeCapabilityDescribeResult(allocator, event.payload.capability_describe_result),
        .protocol_error => protocol.serializeError(allocator, event.payload.protocol_error),
        .context_request_needed => error.ContextRequestNeededIsOutboundOnly,
    };
}
```

Create `src/unseal/a2d/replay.zig` by moving the current tracker behavior out of `src/unseal/runtime/message_tracker.zig`.

During migration, keep runtime compatibility shims:

```zig
// src/unseal/runtime/message_tracker.zig
pub usingnamespace @import("../a2d/replay.zig");

// src/unseal/runtime/a2d_protocol.zig
pub usingnamespace @import("../a2d/envelope.zig");
```

- [ ] **Step 4: Re-run the protocol tests**

Run:

```bash
zig test src/unseal/a2d/envelope.zig
zig test src/unseal/a2d/reply.zig
zig test src/unseal/a2d/replay.zig
```

Expected:
- PASS for envelope parse/normalize
- PASS for reply serialization
- PASS for replay lookup/reuse

- [ ] **Step 5: Commit**

```bash
git add src/unseal/a2d/envelope.zig src/unseal/a2d/reply.zig src/unseal/a2d/replay.zig src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/reply_bridge.zig src/unseal/runtime/message_tracker.zig
git commit -m "refactor(unseal): move a2d wire logic into protocol layer"
```

## Task 3: Make `DeviceRuntimeHost` a pure business host

**Files:**
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/lease_store.zig`
- Modify: `src/unseal/runtime/runtime_manager.zig`
- Modify: `src/unseal/runtime/tool_executor.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] **Step 1: Write failing business-layer tests against typed commands**

Add these tests to `src/unseal/runtime/device_host.zig`:

```zig
const a2d_types = @import("../a2d/types.zig");

test "DeviceRuntimeHost handles typed context.assign without parsing raw JSON" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    var command = try a2d_types.A2DCommand.initContextAssign(testing.allocator, .{
        .message_id = "msg-1",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .sender_user_id = "@agent:hs",
        .sender_device_id = "BOT_AGENT",
        .content_json = "{\"agent\":{\"id\":\"@agent:hs\",\"provider\":\"anthropic\",\"model\":\"claude-opus-4-6\",\"apiKey\":\"sk-live\"},\"expires_at\":4102444800000}",
    });
    defer command.deinit(testing.allocator);

    var outcome = try fixture.host.handleCommand(command, 1_700_000_000_000);
    defer outcome.deinit(testing.allocator);

    try testing.expectEqual(.lease_assigned, outcome.kind);
}

test "DeviceRuntimeHost emits typed task result for typed task command" {
    const testing = std.testing;
    var fixture = try DeviceHostFixture.initWithLease(testing.allocator);
    defer fixture.deinit();

    var command = try a2d_types.A2DCommand.initTaskExecute(testing.allocator, .{
        .message_id = "msg-2",
        .agent_id = "@agent:hs",
        .lease_id = "lease-1",
        .sender_user_id = "@agent:hs",
        .sender_device_id = "BOT_AGENT",
        .task_id = "task-1",
        .prompt = "hello",
        .room_id = null,
        .thread_id = null,
    });
    defer command.deinit(testing.allocator);

    var events = try fixture.host.handleCommand(command, 1_700_000_000_100);
    defer events.deinit(testing.allocator);

    try testing.expectEqual(.task_accepted, events.items[0].kind);
    try testing.expectEqual(.task_result, events.items[1].kind);
}
```

- [ ] **Step 2: Run the host tests and confirm they fail**

Run:

```bash
zig test src/unseal/runtime/device_host.zig --test-filter "typed"
```

Expected:
- FAIL because `handleCommand(...)` does not exist

- [ ] **Step 3: Add a typed business API and keep a temporary adapter**

Refactor `src/unseal/runtime/device_host.zig` so the primary entry point becomes:

```zig
pub fn handleCommand(
    self: *DeviceRuntimeHost,
    command: a2d_types.A2DCommand,
    now_ms: i64,
) !BusinessEventList {
    return switch (command.kind) {
        .context_request => self.handleContextRequest(command, now_ms),
        .context_assign => self.handleContextAssign(command, now_ms),
        .context_invalidate => self.handleContextInvalidate(command, now_ms),
        .task_execute => self.handleTaskExecute(command, now_ms),
        .task_cancel => self.handleTaskCancel(command, now_ms),
        .tool_execute => self.handleToolExecute(command, now_ms),
        .capability_list => self.handleCapabilityList(command, now_ms),
        .capability_describe => self.handleCapabilityDescribe(command, now_ms),
    };
}
```

Each handler should:
- consume typed payloads only
- return typed `BusinessEventList`
- stop serializing protocol JSON directly

Keep a temporary adapter during migration:

```zig
pub fn handleVerifiedA2D(
    self: *DeviceRuntimeHost,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    content_json: []const u8,
    now_ms: i64,
) !void {
    var command = try a2d_envelope.parseCommand(self.allocator, sender_user_id, sender_device_id, content_json);
    defer command.deinit(self.allocator);

    var events = try self.handleCommand(command, now_ms);
    defer events.deinit(self.allocator);

    try self.emitEvents(events);
}
```

That adapter exists only until Task 4 rewires ingress directly.

- [ ] **Step 4: Re-run the host tests**

Run:

```bash
zig test src/unseal/runtime/device_host.zig --test-filter "typed"
```

Expected:
- PASS for typed context/task handling

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/device_host.zig src/unseal/runtime/lease_store.zig src/unseal/runtime/runtime_manager.zig src/unseal/runtime/tool_executor.zig
git commit -m "refactor(unseal): make device runtime host pure business logic"
```

## Task 4: Rewire ingress to use protocol ingress directly

**Files:**
- Create: `src/unseal/a2d/ingress.zig`
- Create: `src/unseal/a2d/sender.zig`
- Modify: `src/unseal/runtime/ingress.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Test: `src/unseal/a2d/ingress.zig`
- Test: `src/unseal/runtime/ingress.zig`

- [ ] **Step 1: Write failing integration tests for protocol ingress**

Create `src/unseal/a2d/ingress.zig` tests:

```zig
const std = @import("std");

test "A2DIngress forwards verified plaintext to host as typed command" {
    const testing = std.testing;
    var fixture = try IngressFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.ingress.handleVerifiedA2D(
        testing.allocator,
        "@agent:hs",
        "BOT_AGENT",
        \\{"v":1,"msgtype":"task.execute","id":"msg-1","agent_id":"@agent:hs","lease_id":"lease-1","ts":1,"attempt":1,"content":{"task_id":"task-1","prompt":"hello"}}
    );

    try testing.expectEqual(@as(usize, 1), fixture.host_commands_seen);
}
```

Extend `src/unseal/runtime/ingress.zig` with a failing test that asserts attach/start uses protocol ingress instead of channel:

```zig
test "IngressRuntime registers A2DIngress instead of UnsealChannel" {
    const allocator = std.testing.allocator;
    var runtime = try makeTestIngressRuntime(allocator);
    defer runtime.deinit();

    try runtime.start();
    try std.testing.expect(runtime.protocol_ingress != null);
}
```

- [ ] **Step 2: Run the ingress tests and confirm they fail**

Run:

```bash
zig test src/unseal/a2d/ingress.zig
zig test src/unseal/runtime/ingress.zig --test-filter "A2DIngress"
```

Expected:
- FAIL because `A2DIngress` and `sender.zig` do not exist

- [ ] **Step 3: Implement the protocol ingress and outbound sender**

Create `src/unseal/a2d/ingress.zig`:

```zig
const std = @import("std");
const daemon_mod = @import("../matrix/daemon.zig");
const envelope = @import("envelope.zig");
const reply = @import("reply.zig");
const replay = @import("replay.zig");
const sender_mod = @import("sender.zig");
const host_mod = @import("../runtime/device_host.zig");

pub const A2DIngress = struct {
    allocator: std.mem.Allocator,
    host: *host_mod.DeviceRuntimeHost,
    sender: sender_mod.ProtocolSender,
    tracker: replay.ReplayTracker,

    pub fn eventHandler(self: *A2DIngress) daemon_mod.EventHandler {
        return .{
            .ptr = self,
            .vtable = &.{
                .handleA2DEvent = handleA2DEvent,
                .handleD2DEvent = handleD2DEvent,
            },
        };
    }
};
```

Create `src/unseal/a2d/sender.zig`:

```zig
const std = @import("std");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");

pub const ProtocolSender = struct {
    allocator: std.mem.Allocator,
    matrix_client: *client_mod.MatrixClient,
    key_manager: ?*key_manager_mod.KeyManager,
    local_user_id: []const u8,

    pub fn sendA2D(
        self: *ProtocolSender,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        txn_id: []const u8,
        content_json: []const u8,
    ) !void {
        if (self.key_manager) |key_manager| {
            return key_manager.sendEncryptedToUserDevices(
                self.allocator,
                self.local_user_id,
                target_user_id,
                target_device_id,
                events_mod.EVENT_A2D,
                content_json,
                txn_id,
            );
        }
        return error.MissingKeyManager;
    }
};
```

Rewire `src/unseal/runtime/ingress.zig`:
- replace `channel: channel_mod.UnsealChannel` with protocol ingress fields
- stop calling `registerHandler(self.channel.eventHandler())`
- construct `DeviceRuntimeHost`, `ProtocolSender`, and `A2DIngress`
- `bootstrapCloudAgents()` should call the new sender-based `context.request`

- [ ] **Step 4: Re-run the ingress tests**

Run:

```bash
zig test src/unseal/a2d/ingress.zig
zig test src/unseal/runtime/ingress.zig --test-filter "A2DIngress"
```

Expected:
- PASS for protocol ingress forwarding
- PASS for ingress runtime wiring without `UnsealChannel`

- [ ] **Step 5: Commit**

```bash
git add src/unseal/a2d/ingress.zig src/unseal/a2d/sender.zig src/unseal/runtime/ingress.zig src/unseal/matrix/daemon.zig
git commit -m "refactor(unseal): route verified a2d through protocol ingress"
```

## Task 5: Delete `src/unseal/channel.zig` from the production path and clean exports

**Files:**
- Delete: `src/unseal/channel.zig`
- Modify: `src/unseal/runtime/root.zig`
- Modify: `src/unseal/matrix/events.zig`
- Modify: `src/unseal/runtime/a2d_entry.zig`
- Modify: `src/unseal/runtime/reply_bridge.zig`
- Test: `src/unseal/runtime/ingress.zig`
- Test: `src/unseal/matrix/daemon.zig`

- [ ] **Step 1: Write a guard test that production ingress no longer references `UnsealChannel`**

Append this test to `src/unseal/runtime/ingress.zig`:

```zig
test "IngressRuntime no longer depends on UnsealChannel" {
    comptime {
        if (@hasField(IngressRuntime, "channel")) {
            @compileError("IngressRuntime must not retain UnsealChannel after A2D refactor");
        }
    }
}
```

Add a daemon integration test ensuring live A2D dispatch still works without channel:

```zig
test "MatrixDaemon syncOnce dispatches verified A2D to A2DIngress" {
    const testing = std.testing;
    var fixture = try A2DTransportFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.daemon.syncOnce(testing.allocator);
    try testing.expectEqual(@as(usize, 1), fixture.protocol_ingress_calls);
}
```

- [ ] **Step 2: Run the guard tests and confirm they fail**

Run:

```bash
zig test src/unseal/runtime/ingress.zig --test-filter "UnsealChannel"
zig test src/unseal/matrix/daemon.zig --test-filter "A2DIngress"
```

Expected:
- FAIL because `IngressRuntime` still has `channel`
- FAIL or compile error because daemon fixtures still assume `UnsealChannel`

- [ ] **Step 3: Remove the remaining channel-based code path**

Delete `src/unseal/channel.zig`.

Clean the remaining references:

```zig
// src/unseal/runtime/root.zig
// remove A2DEntry export once protocol ingress is the only path
// remove ReplyBridge export if reply encoding now lives in src/unseal/a2d/reply.zig

// src/unseal/matrix/events.zig
// keep only constants and event-type helpers; delete legacy A2D business structs
```

Also remove temporary compatibility shims created in Tasks 2 and 3:
- `src/unseal/runtime/a2d_protocol.zig`
- `src/unseal/runtime/message_tracker.zig`
- `src/unseal/runtime/a2d_entry.zig`
- `src/unseal/runtime/reply_bridge.zig`

If any are still needed for tests, replace them with narrow re-exports into the new `src/unseal/a2d/**` package instead of leaving business logic duplicated.

- [ ] **Step 4: Re-run the guard and daemon tests**

Run:

```bash
zig test src/unseal/runtime/ingress.zig --test-filter "UnsealChannel"
zig test src/unseal/matrix/daemon.zig --test-filter "A2DIngress"
```

Expected:
- PASS, with no production `UnsealChannel` references left

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/root.zig src/unseal/matrix/events.zig src/unseal/runtime/ingress.zig src/unseal/matrix/daemon.zig
git rm src/unseal/channel.zig
git commit -m "refactor(unseal): remove channel from production a2d path"
```

## Task 6: Run full verification and update runtime docs

**Files:**
- Modify: `docs/harness/unseal-runtime-boundary.md`
- Modify: `src/unseal/AGENTS.md`
- Modify: `docs/superpowers/plans/2026-04-09-unseal-a2d-three-layer-runtime-refactor.md`
- Test: repo-wide build/test commands

- [ ] **Step 1: Update docs to describe the new three-layer runtime**

Update `docs/harness/unseal-runtime-boundary.md` to state:

```markdown
- Matrix transport is responsible only for sync, to-device, sender verification, and Olm/Megolm.
- A2D protocol lives under `src/unseal/a2d/**`.
- Runtime business lives under `src/unseal/runtime/**`.
- `src/unseal/channel.zig` is no longer part of the production A2D path.
```

Update `src/unseal/AGENTS.md` with the same boundary summary so future agents stop reintroducing mixed layers.

- [ ] **Step 2: Run focused tests for the new layers**

Run:

```bash
zig test src/unseal/a2d/root.zig
zig test src/unseal/runtime/device_host.zig
zig test src/unseal/runtime/ingress.zig
zig test src/unseal/matrix/daemon.zig --test-filter "A2D"
```

Expected:
- PASS for protocol, business, and transport integration coverage

- [ ] **Step 3: Run repo-wide verification**

Run:

```bash
zig build test --summary all
zig build -Doptimize=ReleaseSmall
```

Expected:
- `zig build test --summary all` passes with zero failures
- `zig build -Doptimize=ReleaseSmall` builds cleanly

- [ ] **Step 4: Mark plan status as complete**

Update the status block at the top of this file:

```markdown
- [x] Task 1: Introduce a dedicated A2D protocol package
- [x] Task 2: Move envelope, reply, and replay logic into the protocol layer
- [x] Task 3: Make `DeviceRuntimeHost` a pure business host
- [x] Task 4: Rewire ingress to use protocol ingress directly
- [x] Task 5: Delete `src/unseal/channel.zig` from the production path and clean exports
- [x] Task 6: Run full verification and update runtime docs
```

- [ ] **Step 5: Commit**

```bash
git add docs/harness/unseal-runtime-boundary.md src/unseal/AGENTS.md docs/superpowers/plans/2026-04-09-unseal-a2d-three-layer-runtime-refactor.md
git commit -m "docs(unseal): document three-layer a2d runtime architecture"
```
