# Device Verification Flow Design

> Document version: v1.0  
> Date: 2025-04-05  
> Status: Approved

---

## Overview

This document describes the device verification flow for the NullClaw Matrix client. Device verification is required for end-to-end encryption (E2EE) support and ensures secure communication between devices.

## Goals

1. **Mandatory at login**: Device verification is required before using the application
2. **Multiple methods**: Support both device-to-device verification and recovery key
3. **CLI-friendly**: Work in terminal environment with fallback options
4. **Matrix spec compliant**: Follow MSC1756 and MSC3061

---

## Architecture

### State Machine

```
LOGIN_SUCCESS
    |
    v
CHECK_DEVICE_STATUS ──verified──> COMPLETE
    |                               |
    | unverified                    | save credentials
    v                               v
DEVICE_VERIFICATION ──success──> COMPLETE
    |                               |
    | failed/timeout                |
    v                               |
RECOVERY_KEY ──success─────────> COMPLETE
    |
    | failed
    v
ERROR (exit with message)
```

### States

| State | Description | Transitions |
|-------|-------------|-------------|
| `CHECK_DEVICE_STATUS` | Query current device verification status | Verified → `COMPLETE`<br>Unverified → `DEVICE_VERIFICATION` |
| `DEVICE_VERIFICATION` | Show QR code or emoji, wait for verification from another device | Success → `COMPLETE`<br>Failure/Timeout → `RECOVERY_KEY` |
| `RECOVERY_KEY` | Prompt for recovery key input | Success → `COMPLETE`<br>Failure → `ERROR` |
| `COMPLETE` | Verification successful, save credentials with verified flag | - |
| `ERROR` | Verification failed, exit with error message | - |

---

## Components

### 1. Core Verification Module

**File**: `src/crypto/device_verification.zig`

```zig
pub const DeviceVerificationState = enum {
    check_status,
    device_verification,
    recovery_key,
    complete,
    error,
};

pub const DeviceVerification = struct {
    state: DeviceVerificationState,
    device_id: []const u8,
    user_id: []const u8,
    
    pub fn start(allocator: Allocator, access_token: []const u8) !void;
    pub fn checkStatus(self: *DeviceVerification) !VerificationStatus;
    pub fn generateQRCode(self: *DeviceVerification) ![]const u8;
    pub fn generateEmoji(self: *DeviceVerification) ![]const [2]u8;
    pub fn verifyRecoveryKey(self: *DeviceVerification, key: []const u8) !bool;
    pub fn pollVerificationStatus(self: *DeviceVerification, timeout_ms: u32) !bool;
};
```

### 2. CLI Presentation Layer

**File**: `src/channels/unseal_verification.zig`

```zig
pub fn displayVerificationMenu() !VerificationMethod;
pub fn displayQRCode(qr_data: []const u8) void;
pub fn displayEmojiChallenge(emoji: []const [2]u8) void;
pub fn promptRecoveryKey() ![]const u8;
pub fn displayVerificationSuccess() void;
pub fn displayVerificationFailed(error: []const u8) void;
```

### 3. Integration Point

**File**: `src/channels/unseal_setup.zig`

Replace the current `verifyCrossSigning` call:

```zig
// After successful login and whoami
const verification = try DeviceVerification.init(allocator, creds.access_token);
try verification.start();

// Run verification flow
const result = try verification.runFlow(.{
    .preferred_method = .qr_code,  // or .emoji, .recovery_key
    .timeout_ms = 120000,          // 2 minutes
    .retry_count = 3,
});

if (result.success) {
    creds.verified = true;
    try saveCredentials(creds_path, creds);
} else {
    return error.DeviceVerificationFailed;
}
```

---

## Verification Methods

### Method 1: ASCII QR Code (Primary)

**Requirements**: Terminal with Unicode and proper font support

**Flow**:
1. Generate device verification request
2. Encode as Matrix `m.key.verification.request` event
3. Display as ASCII QR code in terminal
4. User scans with Element/Matrix client
5. Other device confirms
6. Poll for completion

**Implementation**:
```zig
const qr = try generateQRCode(verification_data);
try displayASCIIQrcode(qr);  // Unicode block characters
```

### Method 2: Emoji Comparison (Fallback)

**Requirements**: Basic terminal with emoji support

**Flow**:
1. Generate SAS (Short Authentication String) emoji
2. Display 7 emoji in terminal
3. User compares with other device's display
4. User confirms match on both devices
5. Complete verification

**Implementation**:
```zig
const emoji = try generateEmojiSAS();
try displayEmojiChallenge(emoji);  // 🔥🌟🍎🐱🚗🌈🎵
```

### Method 3: Recovery Key (Last Resort)

**Requirements**: User has recovery key from initial setup

**Flow**:
1. Prompt for recovery key (secure input)
2. Validate key format (base58-encoded)
3. Use key to sign device keys
4. Upload signatures to server
5. Complete verification

**Implementation**:
```zig
const key = try promptRecoveryKey();
if (try verifyRecoveryKey(key)) {
    try uploadDeviceSignatures();
    return .complete;
}
```

---

## Data Flow

### Device-to-Device Verification

```
1. CLI: POST /keys/device_signing/upload
   Upload unsigned device keys
   
2. CLI: GET /keys/query (self)
   Get current device key information
   
3. CLI: Generate m.key.verification.request
   Start verification process
   
4. CLI: Display QR/Emoji
   Present to user
   
5. Other Device: Scan/Confirm
   User action on phone/desktop
   
6. CLI: PUT /keys/signatures/upload
   Upload signed keys after verification
   
7. CLI: Verify completion
   Check device is now verified
```

### Recovery Key Verification

```
1. CLI: Prompt for recovery key
   Secure user input
   
2. CLI: Decode recovery key
   base58 decode and validate
   
3. CLI: Derive signing keys
   From recovery key material
   
4. CLI: Sign device keys
   Create self-signatures
   
5. CLI: POST /keys/signatures/upload
   Upload signed keys
   
6. CLI: Verify completion
   Device now verified
```

---

## Error Handling

| Error | Cause | Action |
|-------|-------|--------|
| `VerificationTimeout` | No response within timeout | Prompt retry or switch to recovery key |
| `VerificationCancelled` | User cancelled on other device | Prompt retry |
| `InvalidRecoveryKey` | Wrong recovery key | Allow retry (max 3 attempts) |
| `NetworkError` | Connection failed | Exponential backoff retry |
| `ServerError` | Matrix server error | Display error, suggest retry later |

---

## CLI User Experience

### Success Flow

```
$ zig build run

=== Matrix Authentication ===
Click to authorize: https://account.unseal.network/link?code=ABCD12
Waiting for authentication...
Login successful!

=== Device Verification ===
New device detected. Verification required for end-to-end encryption.

Select verification method:
[1] QR Code (scan with Element app) - Recommended
[2] Emoji comparison (7 emojis)
[3] Recovery key

Choice: 1

█████████████████████████
██ ▄▄▄▄▄ █▀▄▀▄█ ▄▄▄▄▄ ██
██ █   █ █ ▄▀▄ █ █   █ ██
██ █▄▄▄█ █▀ ▀ ▀█ █▄▄▄█ ██
██▄▄▄▄▄▄▄█ ▀ █ ▀▄▄▄▄▄▄▄██
██ ▄▀█▀▄▄▄▀▄▀█▀▄▀▄▀█▀▀▄██
█████████████████████████

Scan this QR code with your Element/Matrix client
Waiting for verification from @user:server.com's device...

[✓] Device verified successfully!

Credentials saved.
```

### Error Flow

```
=== Device Verification ===

Select verification method:
[1] QR Code
[2] Emoji comparison
[3] Recovery key

Choice: 1

QR Code displayed...

Error: Verification timed out (120 seconds)
Would you like to:
[r] Retry with QR code
[e] Try emoji comparison
[k] Use recovery key
[x] Exit

Choice: k

Enter recovery key: [hidden input]

Error: Invalid recovery key (attempt 1/3)

Enter recovery key: [hidden input]

[✓] Device verified successfully!
```

---

## Security Considerations

1. **Recovery key input**: Use hidden input (no echo to terminal)
2. **Key storage**: Never log or persist recovery key
3. **Verification data**: Clear QR/emoji data from memory after use
4. **Timeout**: Max 2 minutes for device-to-device verification
5. **Retry limit**: Max 3 attempts for recovery key

---

## Testing Strategy

### Unit Tests
- QR code generation
- Emoji generation
- Recovery key validation
- State machine transitions

### Integration Tests
- Mock Matrix server responses
- Timeout handling
- Network failure recovery

### E2E Tests
- Full verification flow with test Matrix server
- Recovery key verification flow

---

## Future Enhancements

1. **Cached verification**: Remember verification for same device (fingerprint)
2. **Batch verification**: Verify multiple devices at once
3. **Offline support**: Queue verification for when online
4. **Biometric**: Use system keychain/biometric where available

---

## References

- [MSC1756: Cryptographic key verification](https://github.com/matrix-org/matrix-doc/pull/1756)
- [MSC3061: Sharing keys between devices](https://github.com/matrix-org/matrix-doc/pull/3061)
- [Matrix Spec: End-to-End Encryption](https://spec.matrix.org/v1.9/client-server-api/#end-to-end-encryption)
