# MAS Setup Flow

> **Last updated**: 2026-04-04
> **Applies to:** nullclaw unseal channel (`src/channels/unseal_setup.zig`)

---

## 1. Overview

`unseal_setup.zig` handles the one-time first-launch flow that:

1. Registers an OAuth 2.0 client via RFC 7591 dynamic registration (or reuses a cached one)
2. Authenticates with the Matrix Authentication Service via Device Authorization Grant (RFC 8628)
3. Completes MSC4153 cross-signing key upload (mandatory from April 2026)
4. Persists Matrix credentials to the configured `credentials_path`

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

### Step 1: OAuth 2.0 Client Registration (RFC 7591)

1. Check `UNSEAL_CLIENT_ID` environment variable — use if set
2. Load cached `client.json` — use if found
3. Register a new client via `POST {mas_endpoint}/oauth2/registration`:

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

### Step 2: Authentication via MAS Device Authorization Grant (RFC 8628)

1. `GET {homeserver}/_matrix/client/v3/auth_issuer` → extract `issuer`
2. `GET {issuer}/.well-known/openid-configuration` → extract `device_authorization_endpoint`, `token_endpoint`
3. `POST {device_authorization_endpoint}` with `client_id` → get `device_code`, `user_code`, `verification_uri`
4. Display URL and user code to stderr:

```
=== Matrix Authentication ===
Visit: https://auth.unseal.network/activate?code=WDJB-MJHT
Enter code: WDJB-MJHT
Waiting for authentication...
```

5. Poll `POST {token_endpoint}` every `interval` seconds (default 5s)
6. On success: receive `access_token`
7. `GET /_matrix/client/v3/account/whoami` → extract `user_id`, `device_id`

---

### Step 3: Cross-Signing Key Upload (MSC4153)

Three Ed25519 key pairs are generated:
- **Master key (MSK)**
- **Self-signing key (SSK)**
- **User-signing key (USK)**

Public keys are encoded as unpadded base64 and uploaded:

```
POST /_matrix/client/v3/keys/device_signing/upload
{
  "master_key": { "ed25519:{pubkey}": { "key": "{pubkey}" } },
  "self_signing_key": { ... },
  "user_signing_key": { ... }
}
```

Cross-signing private keys are not persisted after upload.

---

### Step 4: Persist Credentials

Writes to `credentials_path` (from `UnsealConfig`):

```json
{
  "homeserver":   "https://unseal.network",
  "access_token": "...",
  "device_id":    "ABCDEFGH",
  "user_id":      "@alice:unseal.network"
}
```

File permissions: `0600`.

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

- Credentials file is stored with `0600` permissions
- `access_token` is a bearer token; protect it accordingly

### 5.2 Cross-Signing Key Storage

Cross-signing private keys are generated during setup but not persisted after upload.
This is a deliberate trade-off: simpler implementation at the cost of requiring
re-setup if re-signing is needed.
