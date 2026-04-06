# MAS Setup Flow

> **Last updated**: 2026-04-06
> **Applies to:** nullclaw unseal channel (`src/channels/unseal_setup.zig`)

---

## 1. Overview

`unseal_setup.zig` handles the one-time first-launch flow that:

1. Registers an OAuth 2.0 client via RFC 7591 dynamic registration (or reuses a cached one)
2. Guides the user through a four-step terminal sign-in flow for MAS device authorization
3. Persists Matrix credentials to the configured `credentials_path`
4. Uploads device signing keys, performs device verification checks, and may later attempt MSC4153 cross-signing key upload (mandatory from April 2026)

The setup runs automatically when `UnsealChannel` starts and `credentials_path` points
to a file that does not yet exist.

---

## 2. Prerequisites

| Requirement | Notes |
|-------------|-------|
| Matrix account on the configured homeserver | Default: `unseal.network` |
| Network access | To the homeserver and its MAS endpoint |
| An existing Matrix session | On phone or desktop — needed for cross-signing confirmation |

---

## 3. Setup Steps

Before the terminal sign-in flow begins, the channel registers a new OAuth client or reuses a cached one:

1. Check `UNSEAL_CLIENT_ID` environment variable - use if set
2. Load cached `unseal_client.json` - use if found
3. Otherwise, register a new client using the MAS `auth_metadata.registration_endpoint` value:

```json
{
  "client_name": "nullclaw-unseal",
  "grant_types": ["urn:ietf:params:oauth:grant-type:device_code", "refresh_token"],
  "token_endpoint_auth_method": "none",
  "application_type": "native"
}
```

On success (201), the `client_id` is saved alongside the credentials for future runs.

---

### Step 1: Choose Sign-In Mode

1. The terminal prompts for a sign-in mode before any login instructions are printed.
2. `Device Code` shows a short code and verification page.
3. `Link URL` opens a full sign-in link when available.

---

### Step 2: Sign In and Wait

1. `GET {homeserver}/_matrix/client/unstable/org.matrix.msc2965/auth_metadata` -> extract `issuer`, `device_authorization_endpoint`, `token_endpoint`, and `registration_endpoint`
2. `POST {device_authorization_endpoint}` with `client_id` -> get `device_code`, `user_code`, `verification_uri`, and optionally `verification_uri_complete`
3. Render the step as either `Device Code` or `Link URL`:

   - `Device Code` shows the verification page and short code
   - `Link URL` uses `verification_uri_complete` when available, otherwise falls back to `verification_uri`, shows `user_code`, and notes that manual code entry may still be required

```text
Unseal Login
Step 2 of 4: Sign In With Link URL

Open:
https://auth.unseal.network/activate?code=WDJB-MJHT

Note: manual code entry may still be required on the website.

Enter code:
ABCD-1234

Waiting for authentication...
Complete sign-in in your browser to continue.
```

5. Poll `POST {token_endpoint}` every `interval` seconds (default 5s)
6. On success: receive `access_token`
7. `GET /_matrix/client/v3/account/whoami` -> extract `user_id`

---

### Step 3: Login Complete

After token exchange and `whoami`, the terminal shows a login-complete step:

```text
Unseal Login
Step 3 of 4: Login Complete

Authentication succeeded.
Next: device verification.
```

`runDeviceAuth` returns credentials after this screen, and the broader setup then persists them, uploads device keys, runs device verification checks, and may later attempt cross-signing upload on a best-effort basis.

---

### Step 4: Device Verification Placeholder

This step reserves UI space for a future device verification flow. It is emitted immediately after Step 3 as part of the login sequence, but it does not claim that setup stops here.

```text
Unseal Login
Step 4 of 4: Device Verification

This step is reserved for a future device verification UI.
Credentials continue through persistence and follow-on checks after login completes.
```

---

### After the Login UI

Once `runDeviceAuth` returns, the setup continues with persistence and post-login follow-up:

1. Write credentials to `credentials_path`
2. Upload device signing keys
3. Run or check device verification
4. Optionally attempt cross-signing upload later in the setup flow

Three Ed25519 key pairs are generated:
- **Master key (MSK)**
- **Self-signing key (SSK)**
- **User-signing key (USK)**

Public keys are encoded as unpadded base64 and uploaded:

```text
POST /_matrix/client/v3/keys/device_signing/upload
{
  "master_key": { "ed25519:{pubkey}": { "key": "{pubkey}" } },
  "self_signing_key": { ... },
  "user_signing_key": { ... }
}
```

Cross-signing private keys are not persisted after upload.

---

### Persist Credentials

Writes to `credentials_path` (from `UnsealConfig`):

```json
{
  "homeserver":   "https://unseal.network",
  "access_token": "...",
  "device_id":    "ABCDEFGH",
  "user_id":      "@alice:unseal.network"
}
```

The file is treated as sensitive and should be stored with restrictive permissions appropriate to the host environment.

---

## 4. Token Management

### 4.1 Revoked Access Token

If the access token is revoked, the channel fails to sync. Log an error and stop the
channel. The user must re-run setup by deleting the credentials file.

### 4.2 Lost Credentials File

If `credentials_path` does not exist when the channel starts, the setup flow runs
automatically.

---

## 5. Security Considerations

### 5.1 Credential Storage

- Credentials file should be stored with restrictive permissions appropriate to the host environment
- `access_token` is a bearer token; protect it accordingly

### 5.2 Cross-Signing Key Storage

Cross-signing private keys are generated during setup but not persisted after upload.
This is a deliberate trade-off: simpler implementation at the cost of requiring
re-setup if re-signing is needed.
