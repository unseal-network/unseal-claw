# Unseal Chat Command Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a top-level `unseal chat` command that defaults to local agent conversations backed by A2D-discovered runtime leases, while also supporting an explicit `--mode online` Matrix-DM single-turn path.

**Architecture:** `unseal chat` becomes a product-facing command separate from `unseal ops`. The command surface parses a shared chat CLI, then dispatches to either a local chat executor that refreshes agent configuration through A2D and runs turns inside the existing local runtime manager, or an online chat executor that reuses the existing Matrix DM send/read path for single-turn requests. Local mode keeps conversational context only in process-local temporary session state; online mode does not offer REPL support in this version. Successful single-turn text output prints only the assistant response, and `--json` returns structured output with `assistant_output` plus online DM room metadata.

**Tech Stack:** Zig 0.15.2, existing `src/unseal/runtime/**` lease/runtime manager stack, existing Matrix client/store/send path, OpenSpec, Zig test runner.

---

## File Map

**Create:**
- `openspec/changes/add-unseal-chat-command/proposal.md` — feature proposal for top-level chat command and dual-mode behavior.
- `openspec/changes/add-unseal-chat-command/design.md` — design for local-vs-online command routing, lease refresh, and temporary session policy.
- `openspec/changes/add-unseal-chat-command/tasks.md` — implementation checklist for the feature.
- `openspec/changes/add-unseal-chat-command/specs/unseal-runtime/spec.md` — spec deltas for chat command behavior.
- `docs/superpowers/specs/2026-04-08-unseal-chat-command-design.md` — human-readable design summary for maintainers.
- `src/unseal/chat.zig` — top-level chat command runner and usage/help output.
- `src/unseal/runtime/chat_models.zig` — normalized DTOs for chat requests/results/transcripts.
- `src/unseal/runtime/chat_local.zig` — local-mode lease refresh, runtime warmup, and conversation execution.
- `src/unseal/runtime/chat_online.zig` — online-mode DM resolution and send.
- `src/unseal/runtime/chat_repl.zig` — local-mode REPL loop.

**Modify:**
- `src/unseal/entry.zig` — route `unseal chat ...` to the new command surface and update help text.
- `src/unseal/main.zig` — import path if needed for tests only.
- `src/unseal/runtime/root.zig` — export new chat runtime helpers.
- `src/unseal/runtime/send.zig` — expose any small helper needed by online chat without duplicating DM resolution.
- `src/unseal/ops.zig` — only if a tiny shared helper needs to move out; do not re-entangle `ops` and `chat`.
- `src/root.zig` — export any new `unseal_chat` module if entry tests require it.

**Existing references to read before editing:**
- `src/unseal/entry.zig`
- `src/unseal/ops.zig`
- `src/unseal/runtime/a2d_entry.zig`
- `src/unseal/runtime/execution_request.zig`
- `src/unseal/runtime/runtime_manager.zig`
- `src/unseal/runtime/executor.zig`
- `src/unseal/runtime/lease_store.zig`
- `src/unseal/runtime/send.zig`
- `docs/harness/unseal-runtime-boundary.md`

---

### Task 1: Write the OpenSpec change first

**Files:**
- Create: `openspec/changes/add-unseal-chat-command/proposal.md`
- Create: `openspec/changes/add-unseal-chat-command/design.md`
- Create: `openspec/changes/add-unseal-chat-command/tasks.md`
- Create: `openspec/changes/add-unseal-chat-command/specs/unseal-runtime/spec.md`
- Create: `docs/superpowers/specs/2026-04-08-unseal-chat-command-design.md`

- [ ] **Step 1: Write the failing requirement delta**

```md
## ADDED Requirements
### Requirement: Top-Level Chat Command
The system SHALL provide a top-level `unseal chat` command for direct conversations with a selected cloud agent.

#### Scenario: Default local mode
- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL refresh agent configuration through the verified A2D path when needed
- **AND** execute the conversation locally using the runtime lease for that agent
- **AND** keep the chat transcript only in local temporary process state

#### Scenario: Explicit online mode
- **WHEN** the user runs `unseal chat --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL resolve a Matrix DM room for the target agent
- **AND** send the message through Matrix DM
- **AND** return a structured result that identifies the DM room used

#### Scenario: Json output includes assistant output and room metadata
- **WHEN** the user runs `unseal chat --json --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL return a structured result object
- **AND** that object SHALL include `assistant_output`
- **AND** it SHALL include the DM room metadata used for the online request

#### Scenario: Online mode without a message is unsupported
- **WHEN** the user runs `unseal chat --mode online --agent Cloud Agent`
- **THEN** the command SHALL return an unsupported-operation error
- **AND** it SHALL NOT start a REPL session

#### Scenario: Local mode can enter repl
- **WHEN** the user runs `unseal chat --agent Cloud Agent --repl`
- **THEN** the command SHALL enter a local REPL session
- **AND** it SHALL keep transcript state only in local temporary process state
```

- [ ] **Step 2: Write the proposal and design docs**

```md
# Change: add-unseal-chat-command

## Why
`unseal ops chat` is still an operations surface. Users need a product-facing `chat` command that can either talk to a cloud agent online through Matrix DM or pull the agent configuration locally and talk to the local runtime directly.

## What Changes
- Add top-level `unseal chat`
- Add default `local` mode and explicit `online` mode
- Keep local chat history only in temporary process-local state
- Reuse Matrix DM plumbing only for `online` mode
- Define default text output as assistant response only for successful single-turn invocations
- Add `--json` structured output with `assistant_output`, plus online DM room metadata
- Keep REPL support local-only; online mode remains single-turn only
```

- [ ] **Step 3: Validate the OpenSpec change**

Run: `openspec validate add-unseal-chat-command --strict`
Expected: validation succeeds with no missing scenarios or malformed sections.

- [ ] **Step 4: Commit the spec change**

```bash
git add openspec/changes/add-unseal-chat-command docs/superpowers/specs/2026-04-08-unseal-chat-command-design.md
git commit -m "spec: define unseal chat command"
```

### Task 2: Add top-level `unseal chat` routing and CLI parsing

**Files:**
- Create: `src/unseal/chat.zig`
- Create: `src/unseal/runtime/chat_models.zig`
- Modify: `src/unseal/entry.zig`
- Modify: `src/root.zig`
- Test: `src/unseal/entry.zig`
- Test: `src/unseal/chat.zig`

- [ ] **Step 1: Write the failing parser and entry-routing tests**

```zig
test "parse chat cli defaults to local mode" {
    var parsed = try chat.parseCli(std.testing.allocator, &.{
        "--agent", "Cloud Agent",
        "--message", "hello",
    });
    defer parsed.deinit(std.testing.allocator);

    try std.testing.expectEqual(chat.ChatMode.local, parsed.mode);
    try std.testing.expectEqualStrings("Cloud Agent", parsed.agent_selector);
    try std.testing.expectEqualStrings("hello", parsed.message.?);
}

test "runWithArgs routes top-level chat through entry wiring" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try entry.runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "chat", "--help" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "unseal chat --agent"));
    try std.testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}
```

- [ ] **Step 2: Run the targeted tests and confirm they fail**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "chat cli"`
Expected: FAIL because `chat.zig` and top-level `chat` routing do not exist yet.

- [ ] **Step 3: Add the chat CLI surface**

```zig
pub const ChatMode = enum {
    local,
    online,
};

pub const ParsedCli = struct {
    mode: ChatMode = .local,
    agent_selector: []const u8,
    message: ?[]const u8,
    repl: bool = false,
};

pub fn parseCli(allocator: std.mem.Allocator, args: []const []const u8) !ParsedCli {
    _ = allocator;
    var parsed: ParsedCli = undefined;
    // parse --mode, --agent, --message, --repl/implicit repl
    return parsed;
}
```

```zig
if (std.mem.eql(u8, subcmd, "chat")) {
    var chat_index: usize = 1;
    while (chat_index < args.len) : (chat_index += 1) {
        const arg = args[chat_index];
        if (std.mem.eql(u8, arg, "--unseal-verify-debug")) continue;
        if (std.mem.eql(u8, arg, "chat")) break;
    }
    try chat.run(allocator, if (chat_index + 1 < args.len) args[chat_index + 1 ..] else &.{}, stdout, stderr);
    return;
}
```

- [ ] **Step 4: Re-run the targeted tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "chat cli"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/chat.zig src/unseal/runtime/chat_models.zig src/unseal/entry.zig src/root.zig
git commit -m "feat: add top-level unseal chat command routing"
```

### Task 3: Implement local chat session execution on top of runtime leases

**Files:**
- Create: `src/unseal/runtime/chat_local.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/chat_local.zig`
- Reference: `src/unseal/runtime/execution_request.zig`
- Reference: `src/unseal/runtime/runtime_manager.zig`
- Reference: `src/unseal/runtime/runtime_spec.zig`
- Reference: `src/unseal/runtime/lease_store.zig`

- [ ] **Step 1: Write failing tests for local chat session continuity**

```zig
test "local chat executes first turn from cached lease" {
    var harness = try TestHarness.init(std.testing.allocator);
    defer harness.deinit();

    try harness.saveLease(.{
        .sender_user_id = "@cloud-agent:hs.example",
        .sender_device_id = "AGENTDEV",
        .agent_id = "agent-1",
    });

    var result = try chat_local.runSingleTurn(
        std.testing.allocator,
        &harness.deps,
        .{ .agent_selector = "Cloud Agent", .message = "hello" },
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("agent-1", result.agent_id);
    try std.testing.expectEqual(@as(usize, 1), result.turn_index);
}

test "local chat reuses temporary session history within one repl" {
    var harness = try TestHarness.init(std.testing.allocator);
    defer harness.deinit();

    var session = try chat_local.ChatSession.init(std.testing.allocator, &harness.deps, "agent-1");
    defer session.deinit();

    var first = try session.send("first");
    defer first.deinit(std.testing.allocator);
    var second = try session.send("second");
    defer second.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), second.turn_index);
}
```

- [ ] **Step 2: Run the local chat tests and confirm they fail**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "local chat"`
Expected: FAIL because local chat runtime glue does not exist yet.

- [ ] **Step 3: Implement local chat execution using the existing runtime manager**

```zig
pub const LocalChatDeps = struct {
    lease_store: *runtime_root.LeaseStore,
    runtime_manager: *runtime_root.RuntimeManager,
    selector_resolver: *const fn (std.mem.Allocator, []const u8) anyerror!ResolvedAgent,
    lease_refresher: *const fn (std.mem.Allocator, ResolvedAgent) anyerror!runtime_root.RuntimeLease,
};

fn makeExecutionRequest(
    allocator: std.mem.Allocator,
    lease: runtime_root.RuntimeLease,
    prompt: []const u8,
) !runtime_root.ExecutionRequest {
    return .{
        .sender_user_id = try allocator.dupe(u8, lease.sender_user_id),
        .sender_device_id = try allocator.dupe(u8, lease.sender_device_id),
        .agent_id = try allocator.dupe(u8, lease.agent_id),
        .mode = .conversational_turn,
        .room_id = try allocator.dupe(u8, "local-chat"),
        .thread_id = null,
        .payload = .{ .conversational_turn = .{ .task_id = null, .prompt = try allocator.dupe(u8, prompt) } },
    };
}
```

- [ ] **Step 4: Re-run the local chat tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "local chat"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/chat_local.zig src/unseal/runtime/root.zig
git commit -m "feat: add local unseal chat runtime execution"
```

### Task 4: Add A2D-backed configuration refresh for local mode

**Files:**
- Modify: `src/unseal/runtime/chat_local.zig`
- Modify: `src/unseal/runtime/send.zig` (only if a tiny helper needs exporting)
- Test: `src/unseal/runtime/chat_local.zig`
- Reference: `src/unseal/runtime/a2d_entry.zig`
- Reference: `src/unseal/runtime/lease_store.zig`
- Reference: `src/unseal/runtime/send.zig`

- [ ] **Step 1: Write failing tests for lease refresh behavior**

```zig
test "local chat requests context when lease is missing" {
    var harness = try TestHarness.init(std.testing.allocator);
    defer harness.deinit();

    _ = try chat_local.runSingleTurn(
        std.testing.allocator,
        &harness.deps,
        .{ .agent_selector = "Cloud Agent", .message = "hello" },
    );

    try std.testing.expectEqual(@as(u32, 1), harness.context_request_count);
}

test "local chat refreshes expired lease before executing" {
    var harness = try TestHarness.init(std.testing.allocator);
    defer harness.deinit();

    try harness.saveExpiredLease("agent-1");
    _ = try chat_local.runSingleTurn(std.testing.allocator, &harness.deps, .{ .agent_selector = "Cloud Agent", .message = "hello" });

    try std.testing.expect(harness.refreshed_lease_saved);
}
```

- [ ] **Step 2: Run the lease-refresh tests and confirm they fail**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "lease refresh"`
Expected: FAIL because local chat has no A2D-backed lease refresh yet.

- [ ] **Step 3: Implement a narrow local-mode lease refresher**

```zig
fn ensureFreshLease(
    allocator: std.mem.Allocator,
    deps: *const LocalChatDeps,
    resolved: ResolvedAgent,
    now_ms: i64,
) !runtime_root.RuntimeLease {
    if (try deps.lease_store.load(allocator, resolved.lease_key, now_ms)) |lease| {
        return lease;
    }

    const refreshed = try deps.lease_refresher(allocator, resolved);
    errdefer refreshed.deinit(allocator);
    _ = try deps.lease_store.save(refreshed);
    return refreshed;
}
```

Implementation note: the refresher should send a targeted `context.request` over the existing Matrix/A2D path and then load the resulting saved lease. Do not create a second sync model.

- [ ] **Step 4: Re-run the lease-refresh tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "lease refresh"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/chat_local.zig src/unseal/runtime/send.zig
git commit -m "feat: refresh local chat leases through a2d"
```

### Task 5: Implement online mode on top of Matrix DM

**Files:**
- Create: `src/unseal/runtime/chat_online.zig`
- Modify: `src/unseal/runtime/send.zig` (only to expose tiny reusable helpers)
- Test: `src/unseal/runtime/chat_online.zig`
- Reference: `src/unseal/runtime/send.zig`
- Reference: `src/unseal/ops.zig`

- [ ] **Step 1: Write failing tests for online chat room resolution, send result, and json output**

```zig
test "online chat reuses joined dm room and sends message" {
    var harness = try OnlineHarness.init(std.testing.allocator);
    defer harness.deinit();

    const result = try chat_online.sendSingleTurn(
        std.testing.allocator,
        &harness.deps,
        .{ .agent_user_id = "@cloud-agent:hs.example", .message = "hello" },
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("!dm-room:hs.example", result.room_id);
    try std.testing.expectEqualStrings("direct_message", result.route_kind);
}

test "online chat creates dm room when none exists" {
    var harness = try OnlineHarness.init(std.testing.allocator);
    defer harness.deinit();

    const result = try chat_online.sendSingleTurn(
        std.testing.allocator,
        &harness.deps,
        .{ .agent_user_id = "@cloud-agent:hs.example", .message = "hello" },
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("created", result.direct_message_resolution.?);
}

test "online chat json output includes assistant output and room metadata" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try chat.run(
        std.testing.allocator,
        &.{ "--mode", "online", "--agent", "Cloud Agent", "--message", "hello", "--json" },
        stdout_buf.writer(std.testing.allocator),
        std.io.null_writer,
    );

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"assistant_output\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"dm_room\"") != null);
}
```

- [ ] **Step 2: Run the online chat tests and confirm they fail**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "online chat"`
Expected: FAIL because `chat_online.zig` does not exist yet.

- [ ] **Step 3: Implement online mode by reusing the existing DM send path**

```zig
pub fn sendSingleTurn(
    allocator: std.mem.Allocator,
    deps: *const OnlineChatDeps,
    request: ChatOnlineRequest,
) !ChatOnlineResult {
    const send_result = try runtime_send.sendDirectMessage(
        allocator,
        deps.store,
        deps.matrix,
        deps.key_manager,
        deps.local_user_id,
        request.agent_user_id,
        request.message,
        request.mentions,
        request.reply_to,
    );
    return try buildOnlineResult(allocator, send_result);
}
```

- [ ] **Step 4: Re-run the online chat tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "online chat"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/chat_online.zig src/unseal/runtime/send.zig
git commit -m "feat: add online unseal chat mode"
```

### Task 6: Add local REPL support and single-turn output formatting

**Files:**
- Create: `src/unseal/runtime/chat_repl.zig`
- Modify: `src/unseal/chat.zig`
- Test: `src/unseal/chat.zig`
- Test: `src/unseal/runtime/chat_repl.zig`

- [ ] **Step 1: Write failing tests for single-shot text/json output and local REPL entry behavior**

```zig
test "chat single-shot prints assistant reply and exits" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try chat.run(
        std.testing.allocator,
        &.{ "--agent", "Cloud Agent", "--message", "hello" },
        stdout_buf.writer(std.testing.allocator),
        std.io.null_writer,
    );

    try std.testing.expect(stdout_buf.items.len > 0);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"dm_room\"") == null);
}

test "chat single-shot json includes assistant output" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try chat.run(
        std.testing.allocator,
        &.{ "--agent", "Cloud Agent", "--message", "hello", "--json" },
        stdout_buf.writer(std.testing.allocator),
        std.io.null_writer,
    );

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"assistant_output\"") != null);
}

test "chat repl stops on /exit" {
    var input = std.io.fixedBufferStream("hello\n/exit\n");
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try chat_repl.run(
        std.testing.allocator,
        input.reader(),
        stdout_buf.writer(std.testing.allocator),
        fake_session_driver,
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "assistant:"));
}
```

- [ ] **Step 2: Run the REPL tests and confirm they fail**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "chat repl"`
Expected: FAIL because the REPL loop does not exist yet.

- [ ] **Step 3: Implement the local REPL/session driver and single-turn output formatting**

```zig
pub fn run(
    allocator: std.mem.Allocator,
    reader: anytype,
    writer: anytype,
    driver: *ChatDriver,
) !void {
    while (true) {
        try writer.writeAll("> ");
        const line = try readLineAlloc(allocator, reader);
        defer allocator.free(line);

        if (std.mem.eql(u8, line, "/exit")) return;
        if (line.len == 0) continue;

        const response = try driver.send(line);
        defer response.deinit(allocator);
        try writer.print("assistant: {s}\n", .{response.output});
    }
}
```

- [ ] **Step 4: Re-run the REPL tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "chat repl"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/chat.zig src/unseal/runtime/chat_repl.zig
git commit -m "feat: add unseal chat repl"
```

### Task 7: Final integration coverage and command acceptance

**Files:**
- Modify: `src/unseal/entry.zig`
- Modify: `src/unseal/chat.zig`
- Test: `src/unseal/entry.zig`
- Test: `src/unseal/chat.zig`
- Test: `src/unseal/runtime/chat_local.zig`
- Test: `src/unseal/runtime/chat_online.zig`

- [ ] **Step 1: Add acceptance-style tests for the final user-visible commands**

```zig
test "chat help prints local default and online mode" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(std.testing.allocator);

    try entry.runWithArgs(
        std.testing.allocator,
        &.{ "unseal", "chat", "--help" },
        stdout_buf.writer(std.testing.allocator),
        stderr_buf.writer(std.testing.allocator),
    );

    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "default: local"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "--mode online"));
}

test "chat online single-shot returns dm metadata as json" {
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try chat.run(
        std.testing.allocator,
        &.{ "--mode", "online", "--agent", "Cloud Agent", "--message", "hello", "--json" },
        stdout_buf.writer(std.testing.allocator),
        std.io.null_writer,
    );

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"assistant_output\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"dm_room\"") != null);
}
```

- [ ] **Step 2: Run the targeted chat acceptance tests**

Run: `zig test src/unseal/main.zig -I vendor/libolm -L vendor/libolm -lolm /usr/local/opt/sqlite/lib/libsqlite3.a -I /usr/local/opt/sqlite/include -lc --test-filter "chat "`
Expected: PASS.

- [ ] **Step 3: Run full validation**

Run: `openspec validate add-unseal-chat-command --strict`
Expected: PASS.

Run: `zig build test --summary all`
Expected: PASS with 0 failures.

Run: `zig build -Doptimize=ReleaseSmall`
Expected: PASS.

- [ ] **Step 4: Commit final acceptance coverage**

```bash
git add src/unseal/entry.zig src/unseal/chat.zig src/unseal/runtime/chat_local.zig src/unseal/runtime/chat_online.zig src/unseal/runtime/chat_repl.zig
 git commit -m "test: cover unseal chat command acceptance"
```

## Self-Review Checklist

- Spec coverage: Task 1 establishes the OpenSpec change; Tasks 2-7 cover top-level routing, default local mode, explicit online mode, temporary local session state, Matrix DM online mode, local-only REPL behavior, and the text/`--json` output contract.
- Placeholder scan: no `TODO`/`TBD`; every task has exact files, concrete tests, commands, and commit points.
- Type consistency: plan consistently uses `ChatMode`, `ParsedCli`, `ChatSession`, `LocalChatDeps`, and `OnlineChatDeps`; no conflicting names across tasks.
