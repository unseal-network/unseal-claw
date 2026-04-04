# Golden Principles

These 6 rules prevent the most common forms of agent drift in this codebase.
Each principle is enforced by documentation today; future CI rules are designed in
`docs/harness/future-ci-rules.md`.

---

## 1. Privacy Invariant — Results Never Reach the Cloud Agent

**Rule:** `task.result` and `task.progress` events MUST NOT be sent to the
cloud agent's own Matrix device. The recipient list is always the user's personal
devices, filtered to exclude any device with `x.unseal.unit: true`.

**Why:** The cloud agent is an untrusted entry point. The user's data stays on the
user's devices. Violating this is a security breach, not a bug.

**Counter-example:**
```zig
// WRONG — sends result back to whoever sent the task
try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json_with_agent_device);

// CORRECT — filter to personal devices only, exclude all unseal-unit devices
const recipients = try getPersonalDevices(allocator, mc); // excludes x.unseal.unit
defer allocator.free(recipients);
for (recipients) |r| try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, r.messages_json);
```

---

## 2. Channel Single Source — UnsealChannel Owns Auth State

**Rule:** `UnsealChannel` is the only code that reads or writes the `ApprovalTable`
and `ProviderConfigQueue`. Other modules NEVER access these directly.

**Why:** These are owned by the channel's main loop thread. Shared access introduces
TOCTOU races and locking complexity.

**Counter-example:**
```zig
// WRONG — caller reaching into channel internals
fn onTask(ch: *UnsealChannel) void {
    const cred = ch.provider_queue.?.peek(); // NO — caller must not directly access

// CORRECT — channel exposes only a named method
fn onTask(ch: *UnsealChannel) void {
    const cred = ch.peekProviderConfig(); // channel method controls access
```

---

## 3. Workspace Containment — All Paths Validated Before Tool Execution

**Rule:** Every path passed to a shell or filesystem tool MUST be canonicalized and
verified to have `workspace_dir` as a prefix, with symlinks fully resolved. Path
validation happens before the tool executes, never after.

**Why:** An unvalidated path is an arbitrary code execution / data exfiltration vector.

**Counter-example:**
```zig
// WRONG — use the path as-is
const file = try std.fs.openFileAbsolute(user_provided_path, .{});

// CORRECT — canonicalize and prefix-check first
const real = try std.fs.realpathAlloc(allocator, user_provided_path);
defer allocator.free(real);
if (!std.mem.startsWith(u8, real, workspace_dir)) return error.PathEscape;
const file = try std.fs.openFileAbsolute(real, .{});
```

---

## 4. Config Version Monotonicity — Apply Only When Newer

**Rule:** An incoming config event is applied only if
`incoming.config_version > stored.config_version`. Equal or older versions are
silently discarded.

**Why:** Prevents replay attacks and handles out-of-order Matrix message delivery.
A stale or replayed config could downgrade security settings.

**Counter-example:**
```zig
// WRONG — always apply incoming config
self.config = incoming_config;

// CORRECT — version gate
if (incoming_config.version > self.stored_version) {
    self.config = incoming_config;
    self.stored_version = incoming_config.version;
}
```

---

## 5. TDD Mandatory — Test Before Code

**Rule:** Every new function MUST have a failing test written before the
implementation. Order: (1) write test, (2) run `zig build test` to confirm FAIL,
(3) write minimal implementation, (4) run `zig build test` to confirm PASS,
(5) commit.

**Why:** Tests written after implementation tend to be tautological — they describe
what the code does, not what it should do. Tests written first describe intent.

**Exception:** Pure data structure definitions (no logic) do not require a test first,
but MUST be tested before the file is committed.

---

## 6. Zig ArrayList API — Pass Allocator Everywhere

**Rule:** In Zig 0.15.2, `ArrayList` uses no-init syntax and requires an explicit
allocator on every method call. Violating this causes compile errors.

```zig
// WRONG — all of these fail to compile in 0.15.2:
var list = std.ArrayList(u8).init(allocator);  // no .init()
list.deinit();                                  // missing allocator
list.append(item);                              // missing allocator

// CORRECT:
var list: std.ArrayList(u8) = .empty;
defer list.deinit(allocator);
try list.append(allocator, item);
const slice = try list.toOwnedSlice(allocator);
const writer = list.writer(allocator);
```

**Why:** This is the most common compile error in this codebase. Memorize it.
