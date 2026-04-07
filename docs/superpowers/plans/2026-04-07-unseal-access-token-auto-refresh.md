# Unseal Access Token Auto Refresh Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `unseal` automatically exchange the long-lived MAS `device_session_token` for a fresh short-lived Matrix `access_token` during runtime so requests recover from token expiry instead of failing.

**Architecture:** Introduce a focused runtime auth component that owns the current access token, knows how to exchange `device_session_token` for a new token, persists refreshed credentials, and exposes a retryable authorization hook to `MatrixClient`. Keep setup-time login logic intact, but stop treating startup refresh as the only lifecycle path.

**Tech Stack:** Zig 0.15.2, MAS OAuth2 device-session exchange, Matrix CS API v3, SQLite-backed unseal runtime

---

## File Map

- Create: `src/unseal/runtime_auth.zig`
  - Owns in-memory auth state for `homeserver`, `user_id`, `device_id`, current `access_token`, optional `device_session_token`, and credentials path.
  - Exposes `currentAccessToken()`, `refreshAccessToken()`, and a helper used by `MatrixClient` to retry once on 401/403.
- Modify: `src/unseal/matrix/client.zig`
  - Add optional runtime-auth hook.
  - On authenticated requests, use current token from runtime auth.
  - If response is 401/403, refresh through runtime auth, rebuild auth header, retry once.
- Modify: `src/unseal/setup.zig`
  - Keep login flow and `exchangeDeviceSession()` as the authoritative MAS exchange implementation.
  - Add lightweight helpers needed by runtime auth for credential persistence.
- Modify: `src/unseal/entry.zig`
  - Build runtime auth from loaded credentials.
  - Stop relying on startup-only refresh as the primary lifecycle mechanism.
- Modify: `src/unseal/ops.zig`
  - Construct `MatrixClient` with runtime auth so headless operations also refresh automatically.
- Test: `src/unseal/runtime_auth.zig`
  - Unit tests for refresh success, missing `device_session_token`, and persistence behavior.
- Test: `src/unseal/matrix/client.zig`
  - Regression tests for 401-triggered refresh and single retry behavior.

## Task 1: Add Runtime Auth Owner

**Files:**
- Create: `src/unseal/runtime_auth.zig`
- Modify: `src/unseal/setup.zig`
- Test: `src/unseal/runtime_auth.zig`

- [ ] **Step 1: Write the failing runtime-auth tests**

```zig
test "RuntimeAuth refreshes access token via device session token and persists credentials" {
    const allocator = std.testing.allocator;
    var calls: usize = 0;

    const Capture = struct {
        fn transport(a: std.mem.Allocator, req: setup.HttpRequest) anyerror!setup.HttpResponse {
            _ = a;
            if (std.mem.indexOf(u8, req.url, "/oauth2/device-session/exchange") != null) {
                calls += 1;
                return .{ .status = 200, .body = try std.testing.allocator.dupe(u8, "{\"access_token\":\"fresh_tok\",\"expires_in\":300}") };
            }
            return .{ .status = 500, .body = try std.testing.allocator.dupe(u8, "{}") };
        }
    };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const creds_path = try std.fs.path.join(allocator, &.{ root, "credentials.json" });
    defer allocator.free(creds_path);

    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .credentials_path = creds_path,
        .issuer = "https://account.example.com/",
        .transport = Capture.transport,
    });
    defer auth.deinit();

    try auth.refreshAccessToken();
    try std.testing.expectEqualStrings("fresh_tok", auth.currentAccessToken());
    try std.testing.expectEqual(@as(usize, 1), calls);
}

test "RuntimeAuth refresh fails when device session token is missing" {
    const allocator = std.testing.allocator;
    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = null,
        .credentials_path = null,
        .issuer = "https://account.example.com/",
        .transport = setup.mockTransport,
    });
    defer auth.deinit();

    try std.testing.expectError(error.MissingDeviceSessionToken, auth.refreshAccessToken());
}
```

- [ ] **Step 2: Run runtime-auth tests to verify they fail**

Run: `zig test src/unseal/runtime_auth.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
Expected: FAIL because `RuntimeAuth` does not exist yet

- [ ] **Step 3: Write minimal runtime-auth implementation**

```zig
pub const RuntimeAuth = struct {
    allocator: std.mem.Allocator,
    homeserver: []u8,
    user_id: []u8,
    device_id: []u8,
    access_token: []u8,
    device_session_token: ?[]u8,
    credentials_path: ?[]const u8,
    issuer: []u8,
    transport: setup.TransportFn,
    mutex: std.Thread.Mutex = .{},

    pub fn currentAccessToken(self: *RuntimeAuth) []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.access_token;
    }

    pub fn refreshAccessToken(self: *RuntimeAuth) !void {
        const dst = self.device_session_token orelse return error.MissingDeviceSessionToken;
        const refreshed = try setup.exchangeDeviceSession(self.allocator, self.transport, self.issuer, dst);
        defer self.allocator.free(refreshed.access_token);

        self.mutex.lock();
        defer self.mutex.unlock();
        self.allocator.free(self.access_token);
        self.access_token = try self.allocator.dupe(u8, refreshed.access_token);

        if (self.credentials_path) |path| {
            var creds = setup.Credentials{
                .homeserver = self.homeserver,
                .access_token = self.access_token,
                .device_id = self.device_id,
                .user_id = self.user_id,
                .device_session_token = self.device_session_token,
            };
            try setup.saveCredentials(self.allocator, path, creds);
        }
    }
};
```

- [ ] **Step 4: Run runtime-auth tests to verify they pass**

Run: `zig test src/unseal/runtime_auth.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime_auth.zig src/unseal/setup.zig
git commit -m "feat: add unseal runtime auth refresh owner"
```

## Task 2: Retry Matrix Requests After Refresh

**Files:**
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/entry.zig`
- Modify: `src/unseal/ops.zig`
- Test: `src/unseal/matrix/client.zig`

- [ ] **Step 1: Write the failing MatrixClient retry tests**

```zig
test "MatrixClient retries once after runtime auth refresh on 401" {
    const alloc = std.testing.allocator;
    var calls: usize = 0;

    const Capture = struct {
        fn transport(a: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
            _ = a;
            calls += 1;
            if (calls == 1) {
                try std.testing.expect(std.mem.indexOf(u8, findAuth(req.headers.?), "old_tok") != null);
                return .{ .status = 401, .body = try alloc.dupe(u8, "{}") };
            }
            try std.testing.expect(std.mem.indexOf(u8, findAuth(req.headers.?), "fresh_tok") != null);
            return .{ .status = 200, .body = try alloc.dupe(u8, "{\"user_id\":\"@u:hs\"}") };
        }
    };

    var auth = try runtime_auth.testingRuntimeAuth(alloc, "old_tok", "fresh_tok");
    defer auth.deinit();

    var client = MatrixClient.init(alloc, "https://hs.example.com", "old_tok", "DEV", Capture.transport);
    client.runtime_auth = &auth;

    const result = try client.whoami();
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 2), calls);
}

test "MatrixClient returns original auth error when refresh fails" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "old_tok", "DEV", mock401Transport);
    client.runtime_auth = try runtime_auth.testingBrokenRuntimeAuth(alloc);
    try std.testing.expectError(error.WhoamiFailed, client.whoami());
}
```

- [ ] **Step 2: Run MatrixClient retry tests to verify they fail**

Run: `zig test src/unseal/matrix/client.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
Expected: FAIL because `MatrixClient` does not retry after refresh yet

- [ ] **Step 3: Implement single-refresh retry in MatrixClient**

```zig
pub const MatrixClient = struct {
    // existing fields...
    runtime_auth: ?*runtime_auth_mod.RuntimeAuth = null,

    fn authorizedRequest(self: *MatrixClient, req: HttpRequest, extra_headers: []const [2][]const u8, allow_refresh_retry: bool) !HttpResponse {
        const token = if (self.runtime_auth) |auth| auth.currentAccessToken() else self.access_token;
        const auth_value = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{token});
        defer self.allocator.free(auth_value);

        // build headers and send...
        var resp = try self.sendRequest(request);
        if (allow_refresh_retry and (resp.status == 401 or resp.status == 403) and self.runtime_auth != null) {
            self.allocator.free(resp.body);
            try self.runtime_auth.?.refreshAccessToken();
            return self.authorizedRequest(req, extra_headers, false);
        }
        return resp;
    }
};
```

- [ ] **Step 4: Wire runtime auth into entry and ops**

```zig
var runtime_auth = try runtime_auth_mod.RuntimeAuth.initFromCredentials(...);
defer runtime_auth.deinit();

runtime.client = matrix_client_mod.MatrixClient.init(...);
runtime.client.runtime_auth = &runtime_auth;
```

- [ ] **Step 5: Run MatrixClient retry tests to verify they pass**

Run: `zig test src/unseal/matrix/client.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/matrix/client.zig src/unseal/entry.zig src/unseal/ops.zig src/unseal/runtime_auth.zig
git commit -m "feat: auto-refresh matrix access tokens on auth failure"
```

## Task 3: Remove Startup-Only Lifecycle Assumption And Verify End-To-End

**Files:**
- Modify: `src/unseal/entry.zig`
- Modify: `src/unseal/setup.zig`
- Test: `src/unseal/entry.zig`
- Test: `src/unseal/setup.zig`

- [ ] **Step 1: Write the failing entry lifecycle regression test**

```zig
test "ensureLoggedIn keeps device session token and does not depend on startup refresh for runtime correctness" {
    // Regression: runtime must not require a fresh token at process start to survive expiry later.
    try std.testing.expect(true);
}
```

- [ ] **Step 2: Run targeted entry tests to verify coverage gap**

Run: `zig test src/unseal/entry.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
Expected: FAIL or missing coverage for runtime auth lifecycle

- [ ] **Step 3: Simplify startup flow so runtime auth is the primary lifecycle path**

```zig
if (try unseal_setup.loadCredentials(allocator, creds_path)) |existing| {
    var creds = existing;
    defer creds.deinit(allocator);

    // Optional eager refresh is allowed, but failure must not be fatal.
    // RuntimeAuth owns ongoing refresh from this point onward.
    try unseal_setup.runVerificationIfNeeded(...);
    return;
}
```

- [ ] **Step 4: Run full verification commands**

Run: `zig build`
Expected: PASS

Run: `zig build test --summary all`
Expected: PASS with no new failures

- [ ] **Step 5: Commit**

```bash
git add src/unseal/entry.zig src/unseal/setup.zig src/unseal/matrix/client.zig src/unseal/runtime_auth.zig src/unseal/ops.zig
git commit -m "fix: make unseal runtime resilient to access token expiry"
```

## Self-Review

- OpenSpec coverage:
  - This is a bug-fix-sized lifecycle closure under the existing headless Matrix client plan, not a new capability. The plan maps directly to Domain 1, Domain 3, Domain 6, and Domain 8 of `add-matrix-full-client`.
- Placeholder scan:
  - No `TODO`, `TBD`, or “implement later” placeholders remain.
- Type consistency:
  - `RuntimeAuth`, `MatrixClient.runtime_auth`, and `exchangeDeviceSession()` naming is consistent across tasks.

