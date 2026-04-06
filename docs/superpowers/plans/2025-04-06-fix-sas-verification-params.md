# Fix SAS Verification Parameters Mismatch

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix device verification failure caused by hardcoded SAS parameters not matching Element Web's advertised capabilities.

**Architecture:** Parse the initiator's `m.key.verification.start` message to extract their supported `hashes`, `key_agreement_protocols`, `message_authentication_codes`, and `short_authentication_string` values, then use those in our `m.key.verification.accept` response instead of hardcoded values.

**Tech Stack:** Zig 0.15.2, Matrix SAS verification protocol

---

## Problem Description

Element Web sends `m.key.verification.start` with:
```json
{
  "hashes": ["sha256"],
  "key_agreement_protocols": ["curve25519-hkdf-sha256"],
  "message_authentication_codes": ["hkdf-hmac-sha256", "hkdf-hmac-sha256.v2", "org.matrix.msc3783.hkdf-hmac-sha256"],
  "short_authentication_string": ["decimal", "emoji"]
}
```

Our CLI hardcodes in `sendVerificationAccept`:
```json
{
  "hash": "sha-256",
  "key_agreement_protocol": "curve25519-hkdf-sha256",
  "message_authentication_code": "hkdf-hmac-sha256.v2",
  "short_authentication_string": ["emoji"]
}
```

The mismatch (`sha-256` vs `sha256`) causes Element to reject with `m.unknown_method`.

---

## File Structure

**Files to Modify:**
- `src/crypto/device_verification.zig:1120-1180` - `sendVerificationAccept` function (modify to accept parsed parameters)
- `src/crypto/device_verification.zig:979-1080` - `handleEmojiResponder` function (modify to parse start message and pass parameters)

**Files to Test:**
- `src/crypto/device_verification.zig` - Run existing tests plus new test for parameter parsing

---

## Task 1: Create SAS Parameter Parsing Struct and Function

**Files:**
- Modify: `src/crypto/device_verification.zig:518-520` (after WaitResult definition)
- Test: `zig test src/crypto/device_verification.zig`

- [ ] **Step 1: Add SASParameters struct and parse function after line 518**

Add this code after the `WaitResult` struct definition (around line 518):

```zig
    /// Parsed SAS parameters from m.key.verification.start
    const SASParameters = struct {
        hash: []const u8,  // e.g., "sha256"
        key_agreement_protocol: []const u8,  // e.g., "curve25519-hkdf-sha256"
        message_authentication_code: []const u8,  // e.g., "hkdf-hmac-sha256.v2"
        short_authentication_string: []const u8,  // comma-separated, e.g., "emoji" or "decimal,emoji"
    };

    /// Parse SAS parameters from m.key.verification.start content JSON.
    /// Returns heap-allocated strings that caller must free.
    fn parseSASParameters(self: *DeviceVerification, start_content: []const u8) !SASParameters {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, start_content, .{});
        defer parsed.deinit();

        const root = parsed.value.object;

        // Extract hashes[0]
        const hashes = root.get("hashes") orelse return error.MissingHashes;
        const hash = try self.allocator.dupe(u8, hashes.array.items[0].string);

        // Extract key_agreement_protocols[0]
        const protocols = root.get("key_agreement_protocols") orelse return error.MissingKeyAgreementProtocols;
        const key_agreement_protocol = try self.allocator.dupe(u8, protocols.array.items[0].string);

        // Extract message_authentication_codes - find first one we support
        const macs = root.get("message_authentication_codes") orelse return error.MissingMACs;
        var message_authentication_code: ?[]const u8 = null;
        const supported_macs = [_][]const u8{"hkdf-hmac-sha256.v2", "hkdf-hmac-sha256", "org.matrix.msc3783.hkdf-hmac-sha256"};
        for (supported_macs) |supported| {
            for (macs.array.items) |mac| {
                if (std.mem.eql(u8, mac.string, supported)) {
                    message_authentication_code = try self.allocator.dupe(u8, supported);
                    break;
                }
            }
            if (message_authentication_code != null) break;
        }
        if (message_authentication_code == null) return error.NoSupportedMAC;

        // Extract short_authentication_string - prefer "emoji" if available
        const sas = root.get("short_authentication_string") orelse return error.MissingSAS;
        var short_authentication_string: []const u8 = "emoji";
        var has_emoji = false;
        for (sas.array.items) |s| {
            if (std.mem.eql(u8, s.string, "emoji")) {
                has_emoji = true;
                break;
            }
        }
        if (!has_emoji) {
            // Fall back to first available
            short_authentication_string = try self.allocator.dupe(u8, sas.array.items[0].string);
        } else {
            short_authentication_string = try self.allocator.dupe(u8, "emoji");
        }

        return SASParameters{
            .hash = hash,
            .key_agreement_protocol = key_agreement_protocol,
            .message_authentication_code = message_authentication_code.?,
            .short_authentication_string = short_authentication_string,
        };
    }
```

- [ ] **Step 2: Verify the code compiles**

Run:
```bash
zig build 2>&1 | head -50
```

Expected: Build succeeds with no errors (or unrelated errors from other parts of codebase).

- [ ] **Step 3: Commit**

```bash
git add src/crypto/device_verification.zig
git commit -m "feat: add SAS parameter parsing from verification start message"
```

---

## Task 2: Modify sendVerificationAccept to Accept Dynamic Parameters

**Files:**
- Modify: `src/crypto/device_verification.zig:1120-1180`
- Test: `zig build test --summary all 2>&1 | tail -20`

- [ ] **Step 1: Update sendVerificationAccept function signature and implementation**

Replace the entire `sendVerificationAccept` function (lines 1120-1180 approximately) with:

```zig
    /// Send m.key.verification.accept (responder path).
    /// Uses parameters parsed from the initiator's start message.
    fn sendVerificationAccept(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        commitment_b64: []const u8,
        params: SASParameters,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.accept/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"commitment\":\"{s}\"," ++
                "\"hash\":\"{s}\"," ++
                "\"key_agreement_protocol\":\"{s}\"," ++
                "\"message_authentication_code\":\"{s}\"," ++
                "\"method\":\"m.sas.v1\"," ++
                "\"short_authentication_string\":[{s}]," ++
                "\"transaction_id\":\"{s}\"}}",
            .{
                commitment_b64,
                params.hash,
                params.key_agreement_protocol,
                params.message_authentication_code,
                params.short_authentication_string,
                txn_id,
            },
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            std.log.warn("sendVerificationAccept: status {d}", .{resp.status});
            return error.SendAcceptFailed;
        }
    }
```

- [ ] **Step 2: Verify build succeeds**

Run:
```bash
zig build 2>&1 | head -30
```

Expected: No compilation errors related to sendVerificationAccept.

- [ ] **Step 3: Commit**

```bash
git add src/crypto/device_verification.zig
git commit -m "refactor: sendVerificationAccept accepts dynamic SAS parameters"
```

---

## Task 3: Modify handleEmojiResponder to Parse and Use Parameters

**Files:**
- Modify: `src/crypto/device_verification.zig:979-1030` (early part of handleEmojiResponder)
- Test: `zig build test --summary all`

- [ ] **Step 1: Add parameter parsing at the start of handleEmojiResponder**

Find the beginning of `handleEmojiResponder` (around line 979) and add parameter parsing right after generating the key pair. Replace the first part of the function (up to the sendVerificationAccept call) with:

```zig
    fn handleEmojiResponder(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device: []const u8,
        txn_id: []const u8,
        start_content: []const u8,
        w: anytype,
    ) !VerificationResult {
        // Generate our ephemeral SAS key pair.
        var sas_kp = olm_mod.SasKeyPair.generate();
        const our_pubkey_b64 = try sas_kp.publicKeyBase64(self.allocator);
        defer self.allocator.free(our_pubkey_b64);

        // Parse SAS parameters from the initiator's start message.
        const params = try self.parseSASParameters(start_content);
        defer {
            self.allocator.free(params.hash);
            self.allocator.free(params.key_agreement_protocol);
            self.allocator.free(params.message_authentication_code);
            self.allocator.free(params.short_authentication_string);
        }

        // Compute commitment = base64(SHA-256(our_pubkey_b64 || start_content)).
        const commit_input = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ our_pubkey_b64, start_content });
        defer self.allocator.free(commit_input);
        var commit_hash: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(commit_input, &commit_hash, .{});
        const enc = std.base64.standard_no_pad.Encoder;
        const commitment_b64 = try self.allocator.alloc(u8, enc.calcSize(commit_hash.len));
        defer self.allocator.free(commitment_b64);
        _ = enc.encode(commitment_b64, &commit_hash);

        // Send m.key.verification.accept with parsed parameters.
        try self.sendVerificationAccept(transport, target_device, txn_id, commitment_b64, params);
```

The rest of the function (from `try w.print("Sent accept...` onwards) stays unchanged.

- [ ] **Step 2: Verify build succeeds**

Run:
```bash
zig build 2>&1 | head -30
```

Expected: Clean build with no errors.

- [ ] **Step 3: Commit**

```bash
git add src/crypto/device_verification.zig
git commit -m "fix: use parsed SAS parameters in emoji verification responder"
```

---

## Task 4: Add Test for parseSASParameters

**Files:**
- Modify: `src/crypto/device_verification.zig` (in test section at end of file)
- Test: `zig test src/crypto/device_verification.zig`

- [ ] **Step 1: Add test case at the end of the file (in test section)**

Find the test section at the end of the file and add this test:

```zig
test "parseSASParameters extracts values from Element Web start message" {
    const allocator = std.testing.allocator;

    // Sample start message from Element Web
    const start_content =
        \\{"from_device":"anpFGWJwjE",
        \\\"hashes":["sha256"],
        \\\"key_agreement_protocols":["curve25519-hkdf-sha256"],
        \\\"message_authentication_codes":["hkdf-hmac-sha256","hkdf-hmac-sha256.v2","org.matrix.msc3783.hkdf-hmac-sha256"],
        \\\"method":"m.sas.v1",
        \\\"short_authentication_string":["decimal","emoji"],
        \\\"transaction_id":"test-txn-id"}
    ;

    // Create a minimal DeviceVerification for testing
    var dv = DeviceVerification.init(allocator, "https://example.com", "token", "DEV1", "@user:example.com");
    defer dv.deinit();

    const params = try dv.parseSASParameters(start_content);
    defer {
        allocator.free(params.hash);
        allocator.free(params.key_agreement_protocol);
        allocator.free(params.message_authentication_code);
        allocator.free(params.short_authentication_string);
    }

    // Verify extracted values
    try std.testing.expectEqualStrings("sha256", params.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", params.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256.v2", params.message_authentication_code); // Should pick v2 as first supported
    try std.testing.expectEqualStrings("emoji", params.short_authentication_string); // Should prefer emoji
}
```

- [ ] **Step 2: Run the test**

Run:
```bash
zig test src/crypto/device_verification.zig 2>&1
```

Expected: Test passes.

- [ ] **Step 3: Commit**

```bash
git add src/crypto/device_verification.zig
git commit -m "test: add test for SAS parameter parsing"
```

---

## Task 5: Run Full Test Suite

**Files:**
- Test: All tests in `src/crypto/device_verification.zig`

- [ ] **Step 1: Run all tests**

Run:
```bash
zig build test --summary all 2>&1 | tail -30
```

Expected: All tests pass (or any failures are pre-existing, not related to changes).

- [ ] **Step 2: Format code**

Run:
```bash
zig fmt src/crypto/device_verification.zig
```

- [ ] **Step 3: Final commit**

```bash
git add src/crypto/device_verification.zig
git commit -m "style: format device_verification.zig"
```

---

## Summary

This fix ensures that when acting as a SAS verification responder:
1. We parse the initiator's advertised capabilities from their `m.key.verification.start` message
2. We use their preferred `hash` algorithm (e.g., `"sha256"` not `"sha-256"`)
3. We use their preferred `key_agreement_protocol`
4. We select a mutually supported `message_authentication_code`
5. We respect their `short_authentication_string` preferences

This resolves the `m.unknown_method` cancel that Element Web sends when receiving mismatched parameters.
