## ADDED Requirements

### Requirement: SQLite Persistence Layer
The system SHALL provide a `MatrixStore` struct in `src/matrix/store.zig` that persists all Matrix runtime state — sync token, rooms, room events, to-device events, Olm accounts, Olm sessions, Megolm inbound and outbound sessions, and device keys — to a SQLite database at `~/.nullclaw/matrix.db`.

#### Scenario: Schema initialization on first open
- **WHEN** `MatrixStore.open` is called with a path to a non-existent or empty database
- **THEN** all tables from the design spec schema are created (sync_state, olm_account, olm_sessions, megolm_inbound_sessions, megolm_outbound_sessions, device_keys, otk_counts, rooms, room_members, room_state, room_events, to_device_events) and subsequent open calls do not fail

#### Scenario: Sync token round-trip
- **WHEN** `setSyncToken` is called with a token string
- **THEN** a subsequent `getSyncToken` returns the same token

#### Scenario: Olm account pickle persistence
- **WHEN** `saveOlmAccount` is called with a pickle, identity_key, and signing_key
- **THEN** `loadOlmAccount` returns a row with matching fields; calling `saveOlmAccount` again overwrites the row (single-row table)

#### Scenario: Megolm inbound session persistence
- **WHEN** `saveMegolmInbound` is called with a virtual A2D room ID (prefix `!a2d_`) and `is_a2d=1`
- **THEN** `loadMegolmInbound` with the same session_id and room_id returns the row with `is_a2d=1`

#### Scenario: Recent room events ordered by timestamp
- **WHEN** `getRecentRoomEvents` is called with a room_id and limit N
- **THEN** at most N events are returned ordered by `origin_server_ts` descending

### Requirement: Extended Matrix CS API Client
The system SHALL extend `MatrixClient` in `src/matrix/client.zig` with the full set of Matrix CS API v3 endpoints required for room messaging, key management, and device management.

#### Scenario: sendRoomEvent returns event_id
- **WHEN** `sendRoomEvent` is called with room_id, event_type, content_json, and txn_id
- **THEN** a PUT request is sent to `/_matrix/client/v3/rooms/{roomId}/send/{eventType}/{txnId}` and the returned event_id is a non-empty string

#### Scenario: uploadKeys sends device_keys and one_time_keys
- **WHEN** `uploadKeys` is called with device_keys_json and one_time_keys_json
- **THEN** a POST request is sent to `/_matrix/client/v3/keys/upload` with a JSON body containing both fields

#### Scenario: queryKeys returns raw response
- **WHEN** `queryKeys` is called with a JSON array of user_ids
- **THEN** a POST is sent to `/_matrix/client/v3/keys/query` and the raw response body is returned as an owned slice

#### Scenario: Extended sync result includes rooms and device_lists
- **WHEN** `sync` parses a response containing `rooms.join` entries and `device_lists.changed`
- **THEN** `SyncResult.joined_rooms` contains the room timeline events and `SyncResult.device_lists_changed` contains the changed user IDs

#### Scenario: whoami returns user_id
- **WHEN** `whoami` is called
- **THEN** a GET is sent to `/_matrix/client/v3/account/whoami` and `WhoamiResult.user_id` matches the response

### Requirement: Unified Sync Daemon
The system SHALL provide a `MatrixDaemon` in `src/matrix/daemon.zig` that runs the Matrix sync loop, decrypts all incoming events (Olm for to-device key delivery, Megolm for A2D and room events), persists everything to SQLite, and dispatches A2D/D2D events to registered `EventHandler` vtables in-process.

#### Scenario: A2D event dispatched to registered handler
- **WHEN** a sync response contains an `io.unseal.a2d` to-device event with `algorithm=m.megolm.v1.aes-sha2` and a known Megolm inbound session is in the store
- **THEN** the decrypted plaintext is dispatched synchronously to all registered `EventHandler.handleA2D` callbacks before the next sync iteration starts

#### Scenario: Pending A2D event retried after m.room_key arrives
- **WHEN** an `io.unseal.a2d` event arrives with an unknown session_id
- **THEN** the event is stored in the pending queue; when a subsequent `m.room.encrypted` to-device event containing an `m.room_key` with the matching session_id is decrypted, the pending event is decrypted and dispatched to handlers

#### Scenario: D2D event dispatched without decryption
- **WHEN** a sync response contains an `io.unseal.d2d` to-device event
- **THEN** the raw content_json is dispatched to all registered `EventHandler.handleD2D` callbacks immediately

#### Scenario: OTK replenishment triggered by sync counts
- **WHEN** a sync response includes `device_one_time_keys_count.signed_curve25519 < 20`
- **THEN** `KeyManager.replenishOTK` is called, new OTKs are uploaded via `POST /keys/upload`, and the OlmAccount pickle is persisted to SQLite

#### Scenario: Sync token persisted after each cycle
- **WHEN** a sync response is fully processed
- **THEN** `store.setSyncToken(next_batch)` is called before the next sync request starts

#### Scenario: Multiple handlers receive the same event
- **WHEN** two EventHandlers are registered and an A2D event arrives
- **THEN** both handlers' `handleA2D` callbacks are called with identical arguments

### Requirement: Crypto Key Manager
The system SHALL provide a `KeyManager` in `src/crypto/key_manager.zig` that encapsulates OlmAccount lifecycle, OTK generation and upload, Olm session establishment for to-device messages, Megolm outbound session management with A2D rotation policy (1 message or 60 seconds), and a pending A2D retry queue.

#### Scenario: Virtual A2D room ID generation
- **WHEN** `KeyManager.generateA2DVirtualRoomID` is called with `sender_device_id="SENDERDEV"` and the KeyManager's own `device_id="MYDEV"` on server `"unseal.network"`
- **THEN** the returned string is `"!a2d_SENDERDEV_MYDEV:unseal.network"`

#### Scenario: A2D Megolm session rotation after 1 message
- **WHEN** `megolmEncryptA2D` is called and the existing outbound session has `message_index >= 1`
- **THEN** a new MegolmOutboundSession is created, `is_new_session=true` is returned, the old session is replaced in the store, and the new session_id differs from the previous one

#### Scenario: Olm session established on first encrypt
- **WHEN** `olmEncryptToDevice` is called for a target device that has no existing OlmSession in the store
- **THEN** `client.claimKeys` is called to obtain a one-time key, an outbound OlmSession is created, the message is encrypted, and the session pickle is saved to the store

#### Scenario: Pending retry drains matching events
- **WHEN** two pending A2D events with `session_id="SID1"` and one with `session_id="SID2"` are in the queue
- **THEN** `retryPendingA2D(sender_key, "SID1")` returns exactly two events and the queue contains only the SID2 event

### Requirement: Agent Tools for Matrix Messaging
The system SHALL provide three agent tools in `src/tools/unseal_send.zig` for sending to-device A2D messages, sending room messages, and listing device keys.

#### Scenario: unseal_send_to_device sends encrypted A2D message
- **WHEN** `unseal_send_to_device` tool is executed with `target="@user:hs/DEVID"` and `message="hello"`
- **THEN** the tool builds a `task.execute` A2D payload, encrypts it via Megolm, sends an `io.unseal.a2d` to-device event, and returns `ToolResult.ok("sent")`

#### Scenario: unseal_send_room_message encrypts for encrypted rooms
- **WHEN** `unseal_send_room_message` is executed for a room_id whose `encryption_algorithm` is `m.megolm.v1.aes-sha2` in the store
- **THEN** the message is encrypted with the room's Megolm outbound session and sent as `m.room.encrypted`

#### Scenario: unseal_send_room_message sends plaintext for unencrypted rooms
- **WHEN** `unseal_send_room_message` is executed for a room_id with `encryption_algorithm=NULL` in the store
- **THEN** the message is sent as `m.room.message` without encryption

#### Scenario: unseal_list_devices returns device list
- **WHEN** `unseal_list_devices` is executed with `user_id="@alice:hs"`
- **THEN** `client.queryKeys` is called and the result is returned as a JSON array of `{device_id, identity_key}` objects

### Requirement: Headless CLI Room Commands
The system SHALL add `rooms`, `send`, `history`, and `members` subcommands to the `unseal` CLI. All commands are one-shot (no daemon started) and operate via SQLite reads or direct HTTP sends.

#### Scenario: rooms lists joined rooms from SQLite
- **WHEN** `unseal rooms` is executed with valid credentials and a populated matrix.db
- **THEN** a table of room_id and name is printed to stdout, one row per room from `store.getRooms()`

#### Scenario: history shows decrypted events with fallback label
- **WHEN** `unseal history !room:hs` is executed
- **THEN** events are printed as `[timestamp] sender: message` ordered by recency; events with `event_type=m.room.encrypted` and `decrypted_json=NULL` are printed as `[encrypted, no key]`

#### Scenario: history respects --limit flag
- **WHEN** `unseal history !room:hs --limit 10` is executed
- **THEN** at most 10 events are printed

#### Scenario: send auto-encrypts for encrypted rooms
- **WHEN** `unseal send !room:hs "Hello"` is executed and the room has `encryption_algorithm=m.megolm.v1.aes-sha2`
- **THEN** the message is encrypted and sent as `m.room.encrypted`; the event_id is printed to stdout

#### Scenario: send fails gracefully without credentials
- **WHEN** `unseal history !room:hs` is executed with no credentials file at the expected path
- **THEN** an error message `"Run 'unseal' first to authenticate"` is printed to stderr and the process exits non-zero
