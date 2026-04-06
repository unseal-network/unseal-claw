# Matrix Full Client Design

**Date:** 2026-04-06
**Branch:** feat/unseal-channel
**Status:** Awaiting implementation plan

---

## Overview

NullClaw is fundamentally a Matrix client. The Matrix sync daemon is the runtime entry point — all agent capabilities (UnsealChannel, tools, CLI) are consumers of the unified Matrix event stream. This document describes the full design for evolving the existing partial Matrix implementation into a complete, E2E-encrypted Matrix client with SQLite persistence, headless CLI, and agent tool integration.

---

## Section 1 — Architecture

### Core Principle

Matrix is not a subcommand or peripheral. Running `unseal` starts the Matrix sync daemon. All other capabilities (agent dispatch, CLI send/receive, tools) are built on top of one unified sync loop.

### Layered Architecture

```
┌─────────────────────────────────────────────────────────┐
│                    SQLite (single source of truth)       │
│  sync_state │ rooms │ room_events │ to_device_events     │
│  olm_account │ olm_sessions │ megolm_sessions            │
│  device_keys │ room_members │ room_state                 │
└──────────────────────┬──────────────────────────────────┘
                       │ read/write
         ┌─────────────┴──────────────┐
         │                            │
   ┌─────▼──────┐              ┌──────▼──────┐
   │  Matrix    │              │  Matrix     │
   │  Daemon    │              │  CLI cmds   │
   │ (sync loop)│              │ (one-shot)  │
   └─────┬──────┘              └──────┬──────┘
         │ in-process dispatch         │ read history / send via HTTP
         │                            │
   ┌─────▼──────┐              ┌──────▼──────┐
   │ Unseal     │              │ HTTP Client  │
   │ Channel    │              │ (direct HS)  │
   │ (handler)  │              └─────────────┘
   └────────────┘
```

### Design Decisions

- **SQLite as IPC**: daemon writes all events (decrypted) to SQLite; CLI reads from SQLite for history, sends via direct HTTP for writes.
- **In-process dispatch**: A2D/D2D to-device events are dispatched immediately via registered function pointer handlers — no SQLite polling for real-time agent wakeup.
- **UnsealChannel becomes a handler**: it no longer owns its own sync loop; it registers a dispatch callback with the daemon.
- **Crypto state persisted in SQLite**: OlmAccount, OlmSessions, MegolmSessions survive daemon restarts.

### File Structure

```
src/
  matrix/
    client.zig        ← extended: full Matrix CS API + Unseal custom API
    sync.zig          ← new: full sync response parsing (rooms + to-device + device_lists)
    events.zig        ← extended: room event types
    store.zig         ← new: SQLite persistence layer
    daemon.zig        ← new: sync loop + dispatch handler registry
    api_unseal.zig    ← new: keepsecret.io custom API endpoints
  crypto/
    olm.zig           ← extended: session pickle/unpickle persistence
    megolm.zig        ← extended: inbound session pickle persistence
    sessions.zig      ← extended: load/restore from SQLite
    key_manager.zig   ← new: OTK replenish, key query/claim/distribute
  tools/
    unseal_send.zig   ← new: three agent tools (to-device + room send + list devices)
  channels/
    unseal.zig        ← modified: handler registration mode, sync loop removed
  main.zig            ← modified: default starts daemon; add rooms/send/history commands
```

---

## Section 2 — SQLite Schema + Crypto Persistence + A2D/D2D Key Flow

### SQLite Schema

```sql
-- Sync state (next_batch token, etc.)
CREATE TABLE sync_state (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

-- OlmAccount (single row, loaded at daemon start, written at shutdown)
CREATE TABLE olm_account (
    id          INTEGER PRIMARY KEY CHECK (id = 1),
    pickle      TEXT    NOT NULL,   -- libolm pickle (passphrase-protected)
    identity_key TEXT   NOT NULL,   -- Curve25519 public key
    signing_key  TEXT   NOT NULL,   -- Ed25519 public key
    updated_at  INTEGER NOT NULL
);

-- Olm sessions (per sender_key; used for m.room_key delivery and room message key exchange)
-- NOT used for A2D message encryption (A2D uses Megolm)
CREATE TABLE olm_sessions (
    session_id TEXT    PRIMARY KEY,
    sender_key TEXT    NOT NULL,
    pickle     TEXT    NOT NULL,
    last_used  INTEGER NOT NULL
);
CREATE INDEX idx_olm_sessions_sender ON olm_sessions (sender_key);

-- Megolm inbound sessions (room message decryption + A2D inbound decryption)
-- room_id can be a real room ID or a virtual A2D room ID (!a2d_{userDev}_{agentDev}:{server})
CREATE TABLE megolm_inbound_sessions (
    session_id          TEXT    PRIMARY KEY,
    room_id             TEXT    NOT NULL,
    sender_key          TEXT    NOT NULL,
    signing_key         TEXT    NOT NULL,
    pickle              TEXT    NOT NULL,
    first_known_index   INTEGER NOT NULL DEFAULT 0,
    is_a2d              INTEGER NOT NULL DEFAULT 0   -- 1 if this is an A2D virtual room session
);
CREATE INDEX idx_megolm_inbound_room ON megolm_inbound_sessions (room_id);

-- Megolm outbound sessions (room message encryption + A2D outbound encryption)
-- room_id can be a real room ID or a virtual A2D room ID
-- A2D sessions rotate every 1 message or 60 seconds (aggressive rotation)
CREATE TABLE megolm_outbound_sessions (
    room_id           TEXT    PRIMARY KEY,
    session_id        TEXT    NOT NULL,
    pickle            TEXT    NOT NULL,
    message_index     INTEGER NOT NULL,
    created_at        INTEGER NOT NULL,
    is_a2d            INTEGER NOT NULL DEFAULT 0,
    rotation_messages INTEGER NOT NULL DEFAULT 100,  -- 1 for A2D, 100 for rooms
    rotation_ms       INTEGER NOT NULL DEFAULT 604800000  -- 60000 for A2D, 7 days for rooms
);

-- Device key cache (for Olm encryption before claim/session creation)
CREATE TABLE device_keys (
    user_id      TEXT NOT NULL,
    device_id    TEXT NOT NULL,
    identity_key TEXT NOT NULL,   -- Curve25519
    signing_key  TEXT NOT NULL,   -- Ed25519
    keys_json    TEXT NOT NULL,   -- raw /keys/query response
    verified     INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, device_id)
);

-- One-time key counts
CREATE TABLE otk_counts (
    algorithm TEXT PRIMARY KEY,
    count     INTEGER NOT NULL
);

-- Rooms
CREATE TABLE rooms (
    room_id              TEXT PRIMARY KEY,
    name                 TEXT,
    encryption_algorithm TEXT,    -- "m.megolm.v1.aes-sha2" or NULL
    joined_at            INTEGER
);

-- Room members
CREATE TABLE room_members (
    room_id      TEXT NOT NULL,
    user_id      TEXT NOT NULL,
    membership   TEXT NOT NULL,
    display_name TEXT,
    PRIMARY KEY (room_id, user_id)
);

-- Room state (current state events)
CREATE TABLE room_state (
    room_id    TEXT NOT NULL,
    event_type TEXT NOT NULL,
    state_key  TEXT NOT NULL,
    content_json TEXT NOT NULL,
    PRIMARY KEY (room_id, event_type, state_key)
);

-- Room timeline events
CREATE TABLE room_events (
    event_id         TEXT    PRIMARY KEY,
    room_id          TEXT    NOT NULL,
    sender           TEXT    NOT NULL,
    event_type       TEXT    NOT NULL,
    content_json     TEXT    NOT NULL,   -- original (possibly encrypted) content
    decrypted_json   TEXT,               -- NULL if plaintext or decryption failed
    origin_server_ts INTEGER NOT NULL
);
CREATE INDEX idx_room_events_room_ts ON room_events (room_id, origin_server_ts);

-- To-device events (A2D, D2D, key events, etc.)
CREATE TABLE to_device_events (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    event_type     TEXT    NOT NULL,   -- "m.room.encrypted" / "io.unseal.a2d" / ...
    inner_type     TEXT,               -- decrypted inner type
    sender         TEXT    NOT NULL,
    content_json   TEXT    NOT NULL,   -- raw content
    decrypted_json TEXT,               -- decrypted inner payload
    dispatched     INTEGER NOT NULL DEFAULT 0,
    received_at    INTEGER NOT NULL
);
```

### A2D Encryption Model (Megolm over virtual room ID)

**A2D does NOT use Olm for message encryption.** A2D messages use Megolm with a virtual room ID, sent directly as `io.unseal.a2d` to-device events (not wrapped in `m.room.encrypted`).

**Virtual room ID formula:** `!a2d_{userDeviceID}_{agentDeviceID}:{serverName}`
Both sender and receiver reconstruct the same virtual room ID from device IDs in the message content.

**Receive path (inbound A2D decryption):**
```
Sync returns to-device event (event_type = "io.unseal.a2d")
  │
  ├─ Parse content: { algorithm, sender_key, session_id, device_id, ciphertext }
  ├─ If algorithm == "m.megolm.v1.aes-sha2":
  │     virtualRoomID = "!a2d_{content.device_id}_{myDeviceID}:{serverName}"
  │     Look up MegolmInboundSession(session_id, room_id=virtualRoomID) in SQLite
  │     │
  │     ├─ Session found → MegolmDecrypt(ciphertext) → plaintext
  │     │     UnsealChannel.handle(plaintext)  [IMMEDIATE]
  │     │
  │     └─ Session missing → store pending event keyed by (sender_key, session_id)
  │           (will retry when m.room_key arrives via Olm)
  │
  └─ If no algorithm (plaintext A2D) → UnsealChannel.handle(content) [IMMEDIATE]
  │
  └─ Write to_device_events → SQLite
```

**Send path (outbound A2D encryption):**
```
sendA2D(targetUserID, targetDeviceID, payload):
  virtualRoomID = "!a2d_{myDeviceID}_{targetDeviceID}:{serverName}"
  session = SQLite megolm_outbound_sessions(room_id=virtualRoomID)
  if no session or expired (1 message or 60 seconds):
    create new MegolmOutboundSession
    send m.room_key to targetDeviceID via Olm:
      1. Query device_keys for targetDeviceID identity_key
      2. No OlmSession → POST /keys/claim → create OlmSession → SQLite
      3. Olm-encrypt m.room_key payload → PUT /sendToDevice/m.room.encrypted
  encrypt payload with Megolm → { algorithm, sender_key, session_id, device_id: myDeviceID, ciphertext }
  PUT /sendToDevice/io.unseal.a2d/{txnId}
  update session pickle + message_index → SQLite
```

**m.room_key arrival → retry pending A2D decrypts:**
```
Receive m.room.encrypted to-device event:
  Olm-decrypt → inner type = "m.room_key"
  { room_id, session_id, session_key }
  If room_id matches "!a2d_" prefix:
    Create MegolmInboundSession(is_a2d=1) → SQLite
    Retry all pending events keyed by (sender_key, session_id)
```

### D2D Messages (plaintext — Olm encryption TODO)

D2D (`io.unseal.d2d`) messages are currently sent and received as plaintext to-device events. Olm encryption for D2D is deferred as a future TODO.

```
Receive to-device event (event_type = "io.unseal.d2d"):
  // No decryption — plaintext
  UnsealChannel.handle(content)  [IMMEDIATE]
  Write to_device_events → SQLite
```

### OTK Replenishment (ensures Olm session establishment for room key delivery)

Each sync response includes `device_one_time_keys_count`. When the count drops below threshold (default: 20):

```
OlmAccount.generateOneTimeKeys(needed_count)
POST /keys/upload { one_time_keys: {...} }
OlmAccount.markOneTimeKeysAsPublished()
Write OlmAccount pickle → SQLite
```

### Sending Olm-encrypted m.room_key (used for A2D session key distribution)

```
sendRoomKeyViaOlm(targetUserID, targetDeviceID, room_key_content):
  1. Query SQLite device_keys for targetDeviceID identity_key
  2. No OlmSession → POST /keys/claim → create OlmSession → write SQLite
  3. Olm-encrypt { type: "m.room_key", content: room_key_content }
  4. PUT /sendToDevice/m.room.encrypted/{txnId}
  5. Save OlmSession pickle → SQLite
```

---

## Section 3 — Sync Loop + Megolm Room Encryption

### Sync Loop

```
Daemon startup:
  Load OlmAccount from SQLite
  Load all OlmSession pickles → in-memory SessionCache
  Load all MegolmInboundSession pickles → in-memory MegolmCache
  Load next_batch from SQLite

Main loop:
  GET /sync?since=<next_batch>&timeout=30000
    │
    ├─ to_device.events      → processToDevice()
    ├─ rooms.join            → for each room: updateRoomState() + processTimeline()
    ├─ device_lists.changed  → mark users for key re-query
    ├─ device_one_time_keys_count → replenishOTK() if needed
    │
    ├─ Persist: write OlmAccount + all dirty OlmSession pickles → SQLite
    └─ Write next_batch → SQLite
```

### processToDevice()

```
for each event:
  switch event_type:

  "m.room.encrypted":
    inner = olmDecrypt(event)           // creates or reuses OlmSession
    write OlmSession pickle → SQLite
    dispatch by inner.type:
      "m.room_key":
        if room_id has "!a2d_" prefix:
          storeMegolmInbound(is_a2d=1) → SQLite
          retryPendingA2DDecrypts(sender_key, session_id)
        else:
          storeMegolmInbound(is_a2d=0) → SQLite
          retroactiveDecrypt(room_id, session_id)
      "m.forwarded_room_key" → storeMegolmInbound → retroactiveDecrypt
      "m.room_key_request"   → KeyManager.handleKeyRequest()
    write to_device_events → SQLite

  "io.unseal.a2d":
    parse content.algorithm:
      "m.megolm.v1.aes-sha2":
        virtualRoomID = "!a2d_{content.device_id}_{myDeviceID}:{serverName}"
        session = MegolmCache / SQLite lookup
        session found → decrypt → UnsealChannel.handle()  [IMMEDIATE]
        session missing → storePendingA2DEvent(sender_key, session_id, event)
      no algorithm (plaintext):
        UnsealChannel.handle()  [IMMEDIATE]
    write to_device_events → SQLite

  "io.unseal.d2d":
    // plaintext, Olm encryption TODO
    UnsealChannel.handle()  [IMMEDIATE]
    write to_device_events → SQLite
```

### processTimeline() — Megolm Decryption

```
for each timeline event:
  if event_type != "m.room.encrypted":
    write room_events(decrypted_json=NULL) → SQLite
    continue

  session = MegolmCache.get(content.session_id)
              ?? SQLite megolm_inbound_sessions lookup

  if session found:
    plaintext = megolmDecrypt(session, content.ciphertext)
    write room_events(content_json, decrypted_json=plaintext) → SQLite
  else:
    write room_events(content_json, decrypted_json=NULL) → SQLite
    enqueueKeyRequest(room_id, sender_key, session_id)
    // retroactiveDecrypt() runs when key arrives later
```

### Room Key Distribution (new session or new device)

Triggered when: (a) first encrypted send to a room, (b) `device_lists.changed` includes room members.

```
1. GET /rooms/{roomId}/members
2. POST /keys/query for all member user_ids
3. Create MegolmOutboundSession → get session_key + session_id
4. Write megolm_outbound_sessions → SQLite
5. For each target device:
     if no OlmSession: POST /keys/claim → create OlmSession → SQLite
     Olm-encrypt m.room_key payload → sendToDevice(m.room.encrypted)
```

### Key Request Protocol (decrypt historical messages)

```
Send m.room_key_request (to-device) to known devices:
  { action: "request", room_id, session_id, request_id }

handleKeyRequest(content):
  if requesting device is verified (device_keys.verified = 1):
    send m.forwarded_room_key (Olm-encrypted to-device)
  else:
    ignore

storeMegolmInbound(content, forwarded=true):
  create MegolmInboundSession
  write megolm_inbound_sessions → SQLite
  retroactiveDecrypt(room_id, session_id):
    UPDATE room_events SET decrypted_json = decrypt(content_json)
    WHERE room_id = ? AND decrypted_json IS NULL
```

### Sending Encrypted Room Messages

```
sendEncryptedRoomMessage(room_id, plaintext):
  session = SQLite megolm_outbound_sessions(room_id)
  if no session or expired (>100 messages or >7 days):
    rotate: create new session + re-distribute keys
  ciphertext = megolmEncrypt(session, plaintext)
  update session pickle + message_index → SQLite
  PUT /rooms/{roomId}/send/m.room.encrypted/{txnId}
    { algorithm, ciphertext, session_id, sender_key, device_id }
```

---

## Section 4 — Daemon Startup + CLI Commands

### MAS Authentication (prerequisite for everything)

MAS setup runs before any Matrix runtime initialization. No sync starts until credentials are valid.

```
unseal (no args — default runtime)
  │
  ├─ 1. loadCredentials(credentials_path)
  │       ├─ exists → load
  │       │     └─ device_session_token present → exchangeDeviceSession() → refresh access_token
  │       └─ missing → runMasSetup() [BLOCKING until user completes OAuth flow]
  │             └─ save credentials to file
  │
  ├─ 2. Verify access_token (GET /whoami)
  │
  ├─ ── Matrix runtime init ──
  │
  ├─ 3. MatrixStore.open(~/.nullclaw/matrix.db)
  ├─ 4. MatrixCryptoState.load(store) → OlmAccount + SessionCache + MegolmCache
  ├─ 5. KeyManager.init() → upload/replenish OTK
  ├─ 6. UnsealChannel.init() → register dispatch handler
  ├─ 7. ToolRegistry.register(UnsealSendTool, UnsealSendRoomTool, UnsealListDevicesTool)
  └─ 8. MatrixDaemon.run() → sync loop (foreground)
```

### Graceful Shutdown

On SIGINT/SIGTERM:
1. Stop accepting new sync requests
2. Complete current batch processing
3. Write all OlmSession + MegolmSession + OlmAccount pickles → SQLite
4. Close SQLite

### CLI Commands (top-level, peer to existing commands)

Matrix is not a subcommand. These commands are added at the same level as `agent`, `status`, etc.

```
unseal                     default: start runtime (daemon + agent)
unseal rooms               list joined rooms
unseal send <room> <msg>   send message to room (auto-encrypts if room is encrypted)
unseal history <room>      show room history, --limit N (default 50)
unseal members <room>      list room members
```

To-device send is not exposed as a CLI command — agents use the tool, humans use room messages.

### CLI Command Implementation Pattern

All CLI commands are one-shot (no daemon started):

```
unseal send/history/rooms/members:
  │
  ├─ loadCredentials()
  │     └─ missing → error: "Run 'unseal' first to authenticate", exit
  ├─ refresh token if needed
  ├─ MatrixStore.open(readonly for reads, readwrite for sends)
  └─ execute + exit

unseal history !room:hs [--limit 50]
  → SELECT event_id, sender, origin_server_ts,
           COALESCE(decrypted_json, content_json) as body
    FROM room_events WHERE room_id = ?
    ORDER BY origin_server_ts DESC LIMIT ?
  → display: [timestamp] sender: message
  → "[encrypted, no key]" if both decrypted_json IS NULL and event_type = m.room.encrypted

unseal send !room:hs "Hello"
  → read rooms.encryption_algorithm from SQLite
  → encrypted: load MegolmOutboundSession → encrypt → PUT /send/m.room.encrypted
  → plaintext: PUT /send/m.room.message
  → print: sent <event_id>
```

---

## Section 5 — Agent Tools

Three tools registered in `src/tools/unseal_send.zig`, injected at startup when UnsealChannel is present.

### unseal_send_to_device

Sends an Olm-encrypted to-device message to another agent device.

```json
{
  "name": "unseal_send_to_device",
  "description": "Send a message to another agent running on a specific Matrix device.",
  "parameters": {
    "type": "object",
    "properties": {
      "target":  { "type": "string", "description": "@user:hs or @user:hs/DEVICE_ID" },
      "message": { "type": "string" },
      "encrypt": { "type": "boolean", "default": true }
    },
    "required": ["target", "message"]
  }
}
```

### unseal_send_room_message

Sends a message to a Matrix room (auto-encrypts).

```json
{
  "name": "unseal_send_room_message",
  "description": "Send a message to a Matrix room. Automatically encrypts if the room has encryption enabled.",
  "parameters": {
    "type": "object",
    "properties": {
      "room_id": { "type": "string" },
      "message": { "type": "string" }
    },
    "required": ["room_id", "message"]
  }
}
```

### unseal_list_devices

Queries device list for a user (for targeted to-device sends).

```json
{
  "name": "unseal_list_devices",
  "description": "List Matrix devices for a user.",
  "parameters": {
    "type": "object",
    "properties": {
      "user_id": { "type": "string" }
    },
    "required": ["user_id"]
  }
}
```

### Tool Execution Flow

```
UnsealSendTool.execute(args):
  parse target / room_id / message from JsonObjectMap

  to-device path:
    query SQLite device_keys for target identity_key
    no OlmSession → /keys/claim → create OlmSession → SQLite
    Olm-encrypt io.unseal.a2d payload → m.room.encrypted wrapper
    PUT /sendToDevice/m.room.encrypted/{txnId}
    save OlmSession pickle → SQLite

  room path:
    read rooms.encryption_algorithm from SQLite
    encrypted → load/create MegolmOutboundSession → encrypt → sendRoomEvent
    plaintext → sendRoomEvent(m.room.message)
```

### Tool Registration

```zig
// src/tools/root.zig factory
if (channel_registry.get("unseal")) |ch| {
    try registerTool(UnsealSendTool.init(ch));
    try registerTool(UnsealSendRoomTool.init(ch));
    try registerTool(UnsealListDevicesTool.init(ch));
}
```

---

## API Coverage

### Matrix CS API (src/matrix/client.zig)

Core sync + messaging:
- `GET /sync` (extended: rooms + to-device + device_lists)
- `PUT /rooms/{roomId}/send/{eventType}/{txnId}`
- `GET /rooms/{roomId}/messages` (pagination)
- `GET /rooms/{roomId}/members`
- `GET /joined_rooms`

Keys:
- `POST /keys/upload`
- `POST /keys/query`
- `POST /keys/claim`

To-device:
- `PUT /sendToDevice/{eventType}/{txnId}`

Room membership:
- `POST /rooms/{roomId}/join`
- `POST /rooms/{roomId}/leave`
- `POST /rooms/{roomId}/read_markers`
- `GET /rooms/{roomId}/state`

Auth:
- `GET /account/whoami`

### Unseal Custom API (src/matrix/api_unseal.zig)

All endpoints from `https://keepsecret.io/docs/swagger.json` implemented in a dedicated file to keep separation from standard Matrix CS API.

---

## Constraints

- Zig 0.15.2 only — no new external dependencies beyond existing libolm + SQLite
- OlmAccount pickle passphrase: derived from `device_id` (or configurable via `NULLCLAW_OLM_KEY`)
- DB path: `~/.nullclaw/matrix.db` (adjacent to existing credentials file)
- MegolmOutboundSession rotation: after 100 messages or 7 days, whichever comes first
- OTK replenishment threshold: 20 keys remaining
- history default: 50 events, configurable via `--limit`
