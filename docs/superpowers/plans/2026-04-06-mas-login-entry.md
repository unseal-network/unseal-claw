# MAS Login Entry Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rework the Unseal MAS first-login terminal entry flow so it starts with an explicit sign-in mode selection, presents mode-specific instructions with stronger step framing, and reserves a future device-verification step.

**Architecture:** Keep all OAuth and credential logic inside `src/channels/unseal_setup.zig`, but separate the user-visible entry flow into a few tiny helpers: one for parsing the selected login mode, one for rendering step headers and instruction blocks, one for the Step 4 verification placeholder. Preserve the existing network sequence, polling loop, `whoami`, and credential persistence so the change stays low-risk and presentation-focused.

**Tech Stack:** Zig 0.15.2, existing `std.debug.print` terminal output, existing test suite in `src/channels/unseal_setup.zig`, OpenSpec

---

## Scope Guardrails

- Do not add a TUI dependency or change the terminal I/O model beyond a simple stdin selection prompt.
- Do not change MAS discovery, client registration, token polling, `whoami`, or credential save semantics.
- Do not implement the real device verification step in this change; only reserve its screen and call site.
- Do not spread UI helpers into unrelated modules unless `src/channels/unseal_setup.zig` becomes unreasonably hard to follow.

## File Structure

**Files to Modify:**
- `src/channels/unseal_setup.zig` - Add `LoginMode`, small terminal-rendering helpers, the mode selection prompt, the Step 4 placeholder, and tests.
- `docs/unseal/mas-setup.md` - Update the documented first-login flow to match the new step sequence.

**Files to Create:**
- `openspec/changes/update-unseal-mas-login-entry/proposal.md` - OpenSpec proposal for the UI flow change.
- `openspec/changes/update-unseal-mas-login-entry/tasks.md` - OpenSpec implementation checklist.
- `openspec/changes/update-unseal-mas-login-entry/specs/unseal-setup/spec.md` - Requirements and scenarios for the terminal login flow.

**Files to Check Before Editing:**
- `docs/superpowers/specs/2026-04-06-mas-login-entry-design.md`
- `openspec/changes/update-device-verification-state-machine/proposal.md`
- `openspec/changes/update-device-verification-state-machine/specs/unseal-device-verification/spec.md`

**Validation Commands:**
- `zig test src/channels/unseal_setup.zig`
- `zig build test --summary all`
- `openspec validate update-unseal-mas-login-entry --strict`

### Task 1: Add Login Mode Types and Focused Rendering Tests

**Files:**
- Modify: `src/channels/unseal_setup.zig`
- Test: `src/channels/unseal_setup.zig`

- [ ] **Step 1: Write the failing tests for login mode rendering**

Add these tests near the existing `runDeviceAuth` tests in `src/channels/unseal_setup.zig`:

```zig
test "renderDeviceAuthStep shows url and code for device_code mode" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .device_code,
        "https://example.com/device",
        "ABCD-1234",
        "https://example.com/device?code=ABCD-1234",
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 2 of 4: Sign In With Device Code") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Enter code:") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "ABCD-1234") != null);
}

test "renderDeviceAuthStep shows complete link for link_url mode" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .link_url,
        "https://example.com/device",
        "ABCD-1234",
        "https://example.com/device?code=ABCD-1234",
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 2 of 4: Sign In With Link URL") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.com/device?code=ABCD-1234") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Enter code:") == null);
}

test "renderDeviceAuthStep falls back when verification_uri_complete is absent" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .link_url,
        "https://example.com/device",
        "ABCD-1234",
        null,
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.com/device") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "manual code entry may still be required") != null);
}

test "renderDeviceVerificationPlaceholder reserves step 4" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceVerificationPlaceholder(&aw.writer);

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 4 of 4: Device Verification") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "reserved for a future update") != null);
}
```

- [ ] **Step 2: Run the focused test selection and verify it fails**

Run:

```bash
zig test src/channels/unseal_setup.zig 2>&1 | rg "renderDeviceAuthStep|renderDeviceVerificationPlaceholder|use of undeclared identifier"
```

Expected: FAIL with undefined identifier errors because the new helpers do not exist yet.

- [ ] **Step 3: Add the minimal enum and rendering helpers**

Add these definitions above `runDeviceAuth` in `src/channels/unseal_setup.zig`:

```zig
const LoginMode = enum {
    device_code,
    link_url,
};

fn writeStepHeader(out: *std.Io.Writer, title: []const u8) !void {
    try out.print("\nUnseal Login\n{s}\n\n", .{title});
}

fn renderDeviceAuthStep(
    out: *std.Io.Writer,
    mode: LoginMode,
    verification_uri: []const u8,
    user_code: []const u8,
    verification_uri_complete: ?[]const u8,
) !void {
    switch (mode) {
        .device_code => {
            try writeStepHeader(out, "Step 2 of 4: Sign In With Device Code");
            try out.print("Open:\n{s}\n\n", .{verification_uri});
            try out.print("Enter code:\n{s}\n\n", .{user_code});
        },
        .link_url => {
            try writeStepHeader(out, "Step 2 of 4: Sign In With Link URL");
            const target = verification_uri_complete orelse verification_uri;
            try out.print("Open:\n{s}\n\n", .{target});
            if (verification_uri_complete == null) {
                try out.writeAll("Note: manual code entry may still be required on the website.\n\n");
            }
        },
    }
    try out.writeAll("Waiting for authentication...\n");
    try out.writeAll("Complete sign-in in your browser to continue.\n\n");
}

fn renderDeviceVerificationPlaceholder(out: *std.Io.Writer) !void {
    try writeStepHeader(out, "Step 4 of 4: Device Verification");
    try out.writeAll("This step is reserved for a future update.\n");
    try out.writeAll("Setup currently stops after login completes.\n\n");
}
```

- [ ] **Step 4: Run the focused helper tests and verify they pass**

Run:

```bash
zig test src/channels/unseal_setup.zig
```

Expected: PASS for the new rendering tests and all existing tests in the file.

- [ ] **Step 5: Commit**

```bash
git add src/channels/unseal_setup.zig
git commit -m "feat: add MAS login step renderers"
```

### Task 2: Add Login Mode Prompt and Thread It Through `runDeviceAuth`

**Files:**
- Modify: `src/channels/unseal_setup.zig`
- Test: `src/channels/unseal_setup.zig`

- [ ] **Step 1: Write the failing tests for mode parsing**

Add these tests to `src/channels/unseal_setup.zig`:

```zig
test "parseLoginMode accepts device code selection" {
    try std.testing.expectEqual(LoginMode.device_code, try parseLoginMode("1"));
}

test "parseLoginMode accepts link url selection" {
    try std.testing.expectEqual(LoginMode.link_url, try parseLoginMode("2"));
}

test "parseLoginMode rejects invalid selection" {
    try std.testing.expectError(error.InvalidLoginMode, parseLoginMode("9"));
}
```

- [ ] **Step 2: Run the focused parser tests and verify they fail**

Run:

```bash
zig test src/channels/unseal_setup.zig 2>&1 | rg "parseLoginMode|InvalidLoginMode|use of undeclared identifier"
```

Expected: FAIL because `parseLoginMode` is not defined yet.

- [ ] **Step 3: Implement the parsing helper and prompt**

Add these functions in `src/channels/unseal_setup.zig`:

```zig
fn parseLoginMode(input: []const u8) !LoginMode {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (std.mem.eql(u8, trimmed, "1")) return .device_code;
    if (std.mem.eql(u8, trimmed, "2")) return .link_url;
    return error.InvalidLoginMode;
}

fn readMenuChoice(buf: []u8) ![]const u8 {
    const stdin = std.fs.File.stdin();
    var pos: usize = 0;
    while (pos < buf.len) {
        const n = try stdin.read(buf[pos .. pos + 1]);
        if (n == 0 or buf[pos] == '\n') break;
        pos += 1;
    }
    return std.mem.trim(u8, buf[0..pos], " \t\r\n");
}

fn promptLoginMode() !LoginMode {
    const stderr = std.fs.File.stderr();
    var err_buf: [1024]u8 = undefined;
    var err_writer = stderr.writer(&err_buf);
    const out = &err_writer.interface;

    var in_buf: [32]u8 = undefined;

    while (true) {
        try writeStepHeader(out, "Step 1 of 4: Choose Sign-In Mode");
        try out.writeAll("[1] Device Code\n    Open the auth page and enter a short code\n\n");
        try out.writeAll("[2] Link URL\n    Open a complete sign-in link directly\n\n");
        try out.writeAll("Select a mode [1-2]: ");
        try out.flush();

        const line = try readMenuChoice(&in_buf);
        if (line.len == 0) return error.EndOfStream;
        return parseLoginMode(line) catch {
            try out.writeAll("\nInvalid selection. Enter 1 or 2.\n");
            continue;
        };
    }
}
```

Then update the start of `runDeviceAuth(...)` so the flow begins with:

```zig
    const login_mode = try promptLoginMode();
```

and replace the current direct `std.debug.print` block with:

```zig
    const stderr = std.fs.File.stderr();
    var stderr_buf: [2048]u8 = undefined;
    var stderr_writer = stderr.writer(&stderr_buf);
    try renderDeviceAuthStep(
        &stderr_writer.interface,
        login_mode,
        verification_uri,
        user_code,
        verification_uri_complete,
    );
    try stderr_writer.interface.flush();
```

- [ ] **Step 4: Run the file tests and verify they pass**

Run:

```bash
zig test src/channels/unseal_setup.zig
```

Expected: PASS, including the new login mode parser tests and the existing `runDeviceAuth` tests.

- [ ] **Step 5: Commit**

```bash
git add src/channels/unseal_setup.zig
git commit -m "feat: add MAS login mode selection"
```

### Task 3: Add Success Screen and Reserved Device Verification Step

**Files:**
- Modify: `src/channels/unseal_setup.zig`
- Test: `src/channels/unseal_setup.zig`

- [ ] **Step 1: Write the failing success-screen test**

Add this test to `src/channels/unseal_setup.zig`:

```zig
test "renderLoginCompleteStep announces next verification stage" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderLoginCompleteStep(&aw.writer);

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 3 of 4: Login Complete") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Next: device verification.") != null);
}
```

- [ ] **Step 2: Run the focused success-screen test and verify it fails**

Run:

```bash
zig test src/channels/unseal_setup.zig 2>&1 | rg "renderLoginCompleteStep|use of undeclared identifier"
```

Expected: FAIL because `renderLoginCompleteStep` is not defined yet.

- [ ] **Step 3: Implement the success screen and call the placeholder**

Add this helper:

```zig
fn renderLoginCompleteStep(out: *std.Io.Writer) !void {
    try writeStepHeader(out, "Step 3 of 4: Login Complete");
    try out.writeAll("Authentication succeeded.\n");
    try out.writeAll("Next: device verification.\n\n");
}
```

At the end of `runDeviceAuth(...)`, after `whoami` succeeds and before returning `Credentials`, write:

```zig
    const stderr = std.fs.File.stderr();
    var stderr_buf: [2048]u8 = undefined;
    var stderr_writer = stderr.writer(&stderr_buf);
    const out = &stderr_writer.interface;
    try renderLoginCompleteStep(out);
    try renderDeviceVerificationPlaceholder(out);
    try out.flush();
```

Keep the function behavior unchanged otherwise: return the same credentials as before.

- [ ] **Step 4: Run all setup tests and verify they pass**

Run:

```bash
zig test src/channels/unseal_setup.zig
zig build test --summary all
```

Expected:
- `zig test src/channels/unseal_setup.zig` passes
- `zig build test --summary all` passes with zero leaks

- [ ] **Step 5: Commit**

```bash
git add src/channels/unseal_setup.zig
git commit -m "feat: reserve device verification step in MAS login flow"
```

### Task 4: Update Documentation and OpenSpec Artifacts

**Files:**
- Modify: `docs/unseal/mas-setup.md`
- Create: `openspec/changes/update-unseal-mas-login-entry/proposal.md`
- Create: `openspec/changes/update-unseal-mas-login-entry/tasks.md`
- Create: `openspec/changes/update-unseal-mas-login-entry/specs/unseal-setup/spec.md`

- [ ] **Step 1: Update the MAS setup doc to match the new flow**

Update the Step 2 section in `docs/unseal/mas-setup.md` so the user-visible flow becomes:

```markdown
### Step 2: Authentication via MAS Device Authorization Grant (RFC 8628)

1. `GET {homeserver}/_matrix/client/v3/auth_issuer` → extract `issuer`
2. `GET {issuer}/.well-known/openid-configuration` → extract `device_authorization_endpoint`, `token_endpoint`
3. `POST {device_authorization_endpoint}` with `client_id` → get `device_code`, `user_code`, `verification_uri`
4. CLI shows a dedicated step for choosing sign-in mode:
   - `Device Code`
   - `Link URL`
5. CLI shows a dedicated sign-in step:
   - `Device Code`: prints `verification_uri` and `user_code`
   - `Link URL`: prints `verification_uri_complete` when available, otherwise falls back to `verification_uri`
6. CLI enters the waiting state and polls `POST {token_endpoint}` every `interval` seconds
```
```

- [ ] **Step 2: Add the OpenSpec proposal and requirements**

Create `openspec/changes/update-unseal-mas-login-entry/proposal.md` with:

```markdown
# Change: Update Unseal MAS Login Entry

## Why
The current Unseal MAS first-login flow begins by printing a URL immediately, which works but feels like raw logging instead of a guided setup experience. Users now want a stronger step-by-step terminal flow that starts with a choice between `Device Code` and `Link URL`, while preserving the existing MAS device authorization protocol and reserving a future device-verification stage.

## What Changes
- Add a dedicated Step 1 sign-in mode selection screen to the Unseal MAS login flow.
- Replace the current direct URL print with a mode-specific Step 2 sign-in screen that also enters the waiting state.
- Add an explicit Step 3 login-complete screen and a reserved Step 4 device-verification placeholder.
- Keep token polling, `whoami`, credential persistence, and cross-signing behavior unchanged.

## Impact
- Affected specs: `unseal-setup`
- Affected code: `src/channels/unseal_setup.zig`, `docs/unseal/mas-setup.md`
```
```

Create `openspec/changes/update-unseal-mas-login-entry/specs/unseal-setup/spec.md` with:

```markdown
## ADDED Requirements

### Requirement: Guided MAS Login Mode Selection
The Unseal MAS first-login flow SHALL prompt the user to choose a sign-in mode before printing login instructions or entering the polling state.

#### Scenario: User chooses device code mode
- **WHEN** the CLI receives a valid `Device Code` selection
- **THEN** it enters a dedicated step that prints the verification page and short code before waiting for authentication

#### Scenario: User chooses link url mode
- **WHEN** the CLI receives a valid `Link URL` selection
- **THEN** it enters a dedicated step that prints a complete sign-in link when available before waiting for authentication

### Requirement: Stable MAS Login Step Sequence
The Unseal MAS first-login flow SHALL present the login process as a fixed four-step terminal sequence.

#### Scenario: Successful login reserves the next verification step
- **WHEN** the user completes MAS login successfully
- **THEN** the CLI prints an explicit login-complete step and then a reserved device-verification step placeholder

#### Scenario: Link URL mode falls back gracefully
- **WHEN** the login mode is `Link URL` and MAS does not provide `verification_uri_complete`
- **THEN** the CLI falls back to `verification_uri` and tells the user that manual code entry may still be required
```
```

Create `openspec/changes/update-unseal-mas-login-entry/tasks.md` with:

```markdown
## 1. Implementation

- [ ] 1.1 Add `LoginMode` parsing and dedicated terminal rendering helpers in `src/channels/unseal_setup.zig`
- [ ] 1.2 Update `runDeviceAuth` to prompt for login mode and render the new Step 2 sign-in screen
- [ ] 1.3 Add explicit Step 3 login-complete and Step 4 device-verification placeholder output
- [ ] 1.4 Add regression tests covering both modes, fallback behavior, and the reserved placeholder step
- [ ] 1.5 Update `docs/unseal/mas-setup.md`
- [ ] 1.6 Run `openspec validate update-unseal-mas-login-entry --strict`
- [ ] 1.7 Run `zig build test --summary all`
```
```

- [ ] **Step 3: Validate OpenSpec and verify the plan remains aligned**

Run:

```bash
openspec validate update-unseal-mas-login-entry --strict
```

Expected: `Change 'update-unseal-mas-login-entry' is valid`

- [ ] **Step 4: Commit**

```bash
git add docs/unseal/mas-setup.md openspec/changes/update-unseal-mas-login-entry
git commit -m "docs: add MAS login entry OpenSpec change"
```

### Task 5: Final Verification and Handoff

**Files:**
- Modify: `openspec/changes/update-unseal-mas-login-entry/tasks.md`

- [ ] **Step 1: Mark the OpenSpec checklist complete**

After implementation and tests are done, update `openspec/changes/update-unseal-mas-login-entry/tasks.md` from:

```markdown
- [ ] 1.1 Add `LoginMode` parsing and dedicated terminal rendering helpers in `src/channels/unseal_setup.zig`
```

to:

```markdown
- [x] 1.1 Add `LoginMode` parsing and dedicated terminal rendering helpers in `src/channels/unseal_setup.zig`
```

Repeat for every item in the file.

- [ ] **Step 2: Run the full validation set**

Run:

```bash
openspec validate update-unseal-mas-login-entry --strict
zig build test --summary all
zig build -Doptimize=ReleaseSmall
```

Expected:
- OpenSpec validates cleanly
- All tests pass with zero leaks
- ReleaseSmall build completes successfully

- [ ] **Step 3: Commit**

```bash
git add openspec/changes/update-unseal-mas-login-entry/tasks.md src/channels/unseal_setup.zig docs/unseal/mas-setup.md
git commit -m "feat: improve MAS login entry flow"
```
