## 0. OpenSpec Scaffold

- [ ] 0.1 Create `openspec/changes/add-matrix-full-client/proposal.md`
- [ ] 0.2 Create `openspec/changes/add-matrix-full-client/tasks.md`
- [ ] 0.3 Create `openspec/changes/add-matrix-full-client/specs/matrix-client/spec.md`
- [ ] 0.4 Create `openspec/changes/add-matrix-full-client/specs/unseal-channel/spec.md`
- [ ] 0.5 Run `openspec validate add-matrix-full-client --strict` — no errors
- [ ] 0.6 Commit openspec scaffold

## 1. SQLite Store (`src/matrix/store.zig`)

- [ ] 1.1 Create `src/matrix/store.zig` with `MatrixStore` struct wrapping `*c.sqlite3`
- [ ] 1.2 Implement `MatrixStore.open(allocator, path) !MatrixStore` — `sqlite3_open` + `busy_timeout` + `initSchema`
- [ ] 1.3 Implement `MatrixStore.close(self) void` — `sqlite3_close`
- [ ] 1.4 Implement `MatrixStore.initSchema(self) !void` — `sqlite3_exec` with the full schema DDL from the design spec (all 11 tables + indices)
- [ ] 1.5 Implement `MatrixStore.getSyncToken(self, allocator) !?[]u8` — prepared SELECT from `sync_state`
- [ ] 1.6 Implement `MatrixStore.setSyncToken(self, token) !void` — INSERT OR REPLACE into `sync_state`
- [ ] 1.7 Implement `MatrixStore.upsertRoom(self, room_id, name, encryption_algorithm) !void`
- [ ] 1.8 Implement `MatrixStore.insertRoomEvent(self, event_id, room_id, sender, event_type, content_json, decrypted_json, ts) !void`
- [ ] 1.9 Implement `MatrixStore.insertToDeviceEvent(self, event_type, inner_type, sender, content_json, decrypted_json) !void`
- [ ] 1.10 Implement `MatrixStore.getRecentRoomEvents(self, allocator, room_id, limit) ![]StoredEvent`
- [ ] 1.11 Implement `MatrixStore.saveOlmAccount(self, pickle, identity_key, signing_key) !void`
- [ ] 1.12 Implement `MatrixStore.loadOlmAccount(self, allocator) !?OlmAccountRow`
- [ ] 1.13 Implement `MatrixStore.saveOlmSession(self, session_id, sender_key, pickle) !void`
- [ ] 1.14 Implement `MatrixStore.loadOlmSession(self, allocator, sender_key) !?OlmSessionRow`
- [ ] 1.15 Implement `MatrixStore.saveMegolmInbound(self, session_id, room_id, sender_key, signing_key, pickle, is_a2d) !void`
- [ ] 1.16 Implement `MatrixStore.loadMegolmInbound(self, allocator, session_id, room_id) !?MegolmInboundRow`
- [ ] 1.17 Implement `MatrixStore.saveMegolmOutbound(self, room_id, session_id, pickle, message_index, is_a2d, rotation_messages, rotation_ms) !void`
- [ ] 1.18 Implement `MatrixStore.loadMegolmOutbound(self, allocator, room_id) !?MegolmOutboundRow`
- [ ] 1.19 Implement `MatrixStore.saveDeviceKey(self, user_id, device_id, identity_key, signing_key, keys_json) !void`
- [ ] 1.20 Implement `MatrixStore.loadDeviceKey(self, allocator, user_id, device_id) !?DeviceKeyRow`
- [ ] 1.21 Implement `MatrixStore.getRooms(self, allocator) ![]RoomRow`
- [ ] 1.22 Write tests using `std.testing.tmpDir` + actual SQLite operations for each public method
- [ ] 1.23 Run `zig build test --summary all` — all tests pass, zero leaks

## 2. Extended Matrix HTTP Client (`src/matrix/client.zig`)

- [ ] 2.1 Add `WhoamiResult` struct: `{ user_id: []u8, device_id: ?[]u8 }`
- [ ] 2.2 Add `RoomMessagesResult` struct: `{ start: []u8, end: ?[]u8, chunk: []TimelineEvent }`
- [ ] 2.3 Add `RoomMember` struct: `{ user_id: []u8, membership: []u8, display_name: ?[]u8 }`
- [ ] 2.4 Add `OtkCounts` struct: `{ curve25519: ?u32, signed_curve25519: ?u32 }`
- [ ] 2.5 Add `JoinedRoom` struct: `{ room_id: []u8, timeline: []TimelineEvent, state: []StateEvent }`
- [ ] 2.6 Add `TimelineEvent` struct: `{ event_id: []u8, sender: []u8, event_type: []u8, content_json: []u8, origin_server_ts: i64 }`
- [ ] 2.7 Add `StateEvent` struct: `{ event_type: []u8, state_key: []u8, content_json: []u8 }`
- [ ] 2.8 Extend `SyncResult` to include `joined_rooms: []JoinedRoom`, `device_lists_changed: [][]u8`, `otk_counts: ?OtkCounts`
- [ ] 2.9 Extend `SyncResult.deinit` to free new fields
- [ ] 2.10 Extend `MatrixClient.sync` signature to accept `since: ?[]const u8` and `timeout_ms: u32` parameters (replacing the internal `since_token` mutation)
- [ ] 2.11 Implement `sendRoomEvent(self, room_id, event_type, content_json, txn_id) ![]u8` — PUT `/rooms/{roomId}/send/{eventType}/{txnId}` → returns owned event_id
- [ ] 2.12 Implement `getRoomMessages(self, allocator, room_id, from, limit) !RoomMessagesResult` — GET `/rooms/{roomId}/messages`
- [ ] 2.13 Implement `getRoomMembers(self, allocator, room_id) ![]RoomMember` — GET `/rooms/{roomId}/members`
- [ ] 2.14 Implement `getJoinedRooms(self, allocator) ![][]u8` — GET `/joined_rooms`
- [ ] 2.15 Implement `uploadKeys(self, device_keys_json, one_time_keys_json) !void` — POST `/keys/upload`
- [ ] 2.16 Implement `queryKeys(self, allocator, user_ids_json) ![]u8` — POST `/keys/query` → returns owned raw response JSON
- [ ] 2.17 Implement `claimKeys(self, allocator, one_time_keys_json) ![]u8` — POST `/keys/claim` → returns owned raw response JSON
- [ ] 2.18 Implement `whoami(self, allocator) !WhoamiResult` — GET `/account/whoami`
- [ ] 2.19 Extend `parseSyncResponse` to parse `rooms.join`, `device_lists.changed`, `device_one_time_keys_count`
- [ ] 2.20 Write mock-transport tests for each new method (at least sendRoomEvent, uploadKeys, queryKeys, whoami)
- [ ] 2.21 Run `zig build test --summary all` — zero leaks

## 3. Full Sync Response Parsing (`src/matrix/sync.zig`)

- [ ] 3.1 Create `src/matrix/sync.zig`
- [ ] 3.2 Define `FullSyncResult` struct with `next_batch`, `joined_rooms`, `to_device_events`, `device_lists_changed`, `otk_counts`
- [ ] 3.3 Implement `parseFullSyncResponse(allocator, body) !FullSyncResult` — delegates room parsing to client.zig types
- [ ] 3.4 Implement `FullSyncResult.deinit(self, allocator) void`
- [ ] 3.5 Write tests with sample JSON payloads covering: no rooms, one room with timeline, m.room.encryption state event, device_lists, OTK counts
- [ ] 3.6 Run `zig build test --summary all` — zero leaks

## 4. Crypto Key Manager (`src/crypto/key_manager.zig`)

- [ ] 4.1 Create `src/crypto/key_manager.zig`
- [ ] 4.2 Define `PendingA2DEvent` struct: `{ sender_key: []u8, session_id: []u8, sender: []u8, sender_device: []u8, content_json: []u8 }`
- [ ] 4.3 Define `A2DEncryptResult` struct: `{ ciphertext: []u8, session_id: []u8, sender_key: []u8, is_new_session: bool }`
- [ ] 4.4 Define `StoredKeyInfo` struct: `{ room_id: []u8, session_id: []u8, sender_key: []u8 }`
- [ ] 4.5 Define `KeyManager` struct with fields: `allocator`, `store: *MatrixStore`, `client: *MatrixClient`, `device_id: []const u8`, `server_name: []const u8`, `account: olm.OlmAccount`, `session_cache: sessions.SessionCache`, `pending_a2d: std.ArrayListUnmanaged(PendingA2DEvent)`
- [ ] 4.6 Implement `KeyManager.init(allocator, store, client, device_id, server_name) !KeyManager`
- [ ] 4.7 Implement `KeyManager.deinit(self) void` — free account, session_cache, pending_a2d entries
- [ ] 4.8 Implement `KeyManager.loadFromStore(self) !void` — restore OlmAccount pickle from store; init fresh if none
- [ ] 4.9 Implement `KeyManager.persistToStore(self) !void` — pickle OlmAccount → `store.saveOlmAccount`; pickle dirty OlmSessions → `store.saveOlmSession`
- [ ] 4.10 Implement `KeyManager.replenishOTK(self, otk_counts: OtkCounts) !void` — if signed_curve25519 count < 20: `account.generateOneTimeKeys(needed)` + `client.uploadKeys` + `account.markOneTimeKeysAsPublished` + `persistToStore`
- [ ] 4.11 Implement `KeyManager.generateA2DVirtualRoomID(self, allocator, sender_device_id) ![]u8` — returns `"!a2d_{sender_device_id}_{self.device_id}:{self.server_name}"`
- [ ] 4.12 Implement `KeyManager.olmDecryptToDevice(self, allocator, sender_key, ciphertext_json) ![]u8` — parse `m.room.encrypted` content; `session_cache.decryptToDevice`; write pickle to store
- [ ] 4.13 Implement `KeyManager.olmEncryptToDevice(self, allocator, target_user_id, target_device_id, inner_type, content_json) ![]u8` — load device key from store; claim OTK if no session; `OlmSession.initOutbound`; `session.encrypt`; wrap in `m.room.encrypted` content JSON; write session pickle to store
- [ ] 4.14 Implement `KeyManager.megolmDecryptA2D(self, allocator, sender_device_id, session_id, sender_key, ciphertext) !?[]u8` — virtual room ID from sender_device_id; `store.loadMegolmInbound`; `MegolmInboundSession.fromPickle`; decrypt; return null if session missing
- [ ] 4.15 Implement `KeyManager.megolmEncryptA2D(self, allocator, target_user_id, target_device_id, content_json) !A2DEncryptResult` — virtual room ID from target_device_id; load/check outbound session from store (rotate if message_index >= rotation_messages or age >= rotation_ms); encrypt; update store
- [ ] 4.16 Implement `KeyManager.storeMegolmInboundFromRoomKey(self, allocator, room_key_content_json) !StoredKeyInfo` — parse `{room_id, session_id, session_key}`; `MegolmInboundSession.initFromKey`; pickle; `store.saveMegolmInbound`; return StoredKeyInfo
- [ ] 4.17 Implement `KeyManager.retryPendingA2D(self, sender_key, session_id) []PendingA2DEvent` — drains pending_a2d entries matching (sender_key, session_id); returns owned slice (caller calls deinit on each entry)
- [ ] 4.18 Write tests: virtual room ID generation, OTK replenishment logic (mock transport, count < 20 triggers upload), pending retry queue (store then drain), megolm round-trip (outbound init + encrypt, inbound from room_key + decrypt)
- [ ] 4.19 Run `zig build test --summary all` — zero leaks

## 5. Sync Daemon (`src/matrix/daemon.zig`)

- [ ] 5.1 Create `src/matrix/daemon.zig`
- [ ] 5.2 Define `EventHandler` vtable struct: `ptr: *anyopaque`, `handleA2D: *const fn(*anyopaque, std.mem.Allocator, []const u8, []const u8, []const u8) void`, `handleD2D: *const fn(*anyopaque, std.mem.Allocator, []const u8, []const u8) void`
- [ ] 5.3 Define `MatrixDaemon` struct with fields: `allocator`, `client: *MatrixClient`, `store: *MatrixStore`, `key_manager: *KeyManager`, `handlers: std.ArrayListUnmanaged(EventHandler)`, `running: std.atomic.Value(bool)`
- [ ] 5.4 Implement `MatrixDaemon.init(allocator, client, store, key_manager) MatrixDaemon`
- [ ] 5.5 Implement `MatrixDaemon.deinit(self) void`
- [ ] 5.6 Implement `MatrixDaemon.registerHandler(self, handler: EventHandler) !void`
- [ ] 5.7 Implement `MatrixDaemon.stop(self) void` — `running.store(false, .release)`
- [ ] 5.8 Implement `MatrixDaemon.run(self) !void` — main sync loop (load since token → sync → process → persist → loop)
- [ ] 5.9 Implement `processToDevice(self, allocator, events) !void` — dispatch by event_type: `m.room.encrypted` → olmDecrypt → inner type dispatch; `io.unseal.a2d` → megolmDecryptA2D or pending; `io.unseal.d2d` → handleD2D; write to_device_events to store
- [ ] 5.10 Implement `processJoinedRoom(self, allocator, room_id, joined_room: JoinedRoom) !void` — upsert room (find m.room.encryption state); for each timeline event: if m.room.encrypted → megolm decrypt attempt → insertRoomEvent
- [ ] 5.11 Implement `processA2DEvent(self, allocator, sender, sender_device, content_json) void` — iterate handlers, call handleA2D
- [ ] 5.12 Implement `processD2DEvent(self, allocator, sender, content_json) void` — iterate handlers, call handleD2D
- [ ] 5.13 Write tests: mock store + mock client + mock handler; verify A2D dispatch reaches handler; verify pending event is stored when session missing and retried when room_key arrives; verify D2D dispatch; verify device_lists_changed triggers key re-query; verify OTK replenishment called when counts present
- [ ] 5.14 Run `zig build test --summary all` — zero leaks

## 6. UnsealChannel Refactor (`src/channels/unseal.zig`)

- [ ] 6.1 Remove `syncOnce`, `olmDecrypt`, `parseOlmInnerEvent` from UnsealChannel (logic moved to KeyManager)
- [ ] 6.2 Add `handleA2D(ptr: *anyopaque, allocator: std.mem.Allocator, sender: []const u8, sender_device: []const u8, content_json: []const u8) void` — contains existing `dispatchA2DContent` logic
- [ ] 6.3 Add `handleD2D(ptr: *anyopaque, allocator: std.mem.Allocator, sender: []const u8, content_json: []const u8) void` — contains existing `handleD2DContent` logic
- [ ] 6.4 Add `eventHandler(self: *UnsealChannel) EventHandler` — returns EventHandler vtable pointing to handleA2D/handleD2D
- [ ] 6.5 Update `vtableStart`: init MatrixStore + KeyManager; `daemon.registerHandler(self.eventHandler())`; call `daemon.run()` (in separate thread when running alongside agent via `std.Thread.spawn`, or inline in daemon-only mode)
- [ ] 6.6 Update `vtableStop`: stop daemon; persist OlmAccount; close store
- [ ] 6.7 Update `vtableSend` to use `key_manager.megolmEncryptA2D` for the A2D path (session key delivery via `key_manager.olmEncryptToDevice` if `is_new_session`)
- [ ] 6.8 Write tests: verify handler registration calls handleA2D for A2D events; verify `dispatchA2DContent` routes `task.execute` to dispatch_fn; verify `handleD2DContent` routes auth response to approval_table
- [ ] 6.9 Run `zig build test --summary all` — zero leaks

## 7. Agent Tools (`src/tools/unseal_send.zig`)

- [ ] 7.1 Create `src/tools/unseal_send.zig`
- [ ] 7.2 Implement `UnsealSendToDeviceTool` with `execute(args: JsonObjectMap) !ToolResult` — parse `target` (split on `/` for user_id + device_id); build A2D payload; `key_manager.megolmEncryptA2D`; if `is_new_session` send room key via Olm; send `io.unseal.a2d` via `client.sendToDevice`
- [ ] 7.3 Implement `UnsealSendRoomMessageTool` with `execute(args: JsonObjectMap) !ToolResult` — parse `room_id`, `message`; `store.loadMegolmOutbound` → encrypted path or plaintext; `client.sendRoomEvent`; return event_id
- [ ] 7.4 Implement `UnsealListDevicesTool` with `execute(args: JsonObjectMap) !ToolResult` — parse `user_id`; `client.queryKeys`; parse device list; return JSON array of `{device_id, identity_key}`
- [ ] 7.5 Add parameter JSON for each tool (name, description, parameters schema)
- [ ] 7.6 Register all three tools in `src/tools/root.zig` factory when unseal channel is present
- [ ] 7.7 Write tests: mock client + mock store; verify correct API calls for each tool; verify error when target malformed
- [ ] 7.8 Run `zig build test --summary all` — zero leaks

## 8. CLI Commands (`src/main.zig`)

- [ ] 8.1 Add `cmdRooms(allocator, creds_path) !void` — load credentials → open MatrixStore (readonly) → `store.getRooms()` → print table
- [ ] 8.2 Add `cmdHistory(allocator, creds_path, args) !void` — parse `room_id` and `--limit N` (default 50) → open MatrixStore (readonly) → `store.getRecentRoomEvents` → print `[ts] sender: message`; show `[encrypted, no key]` when event_type is `m.room.encrypted` and decrypted_json is null
- [ ] 8.3 Add `cmdSend(allocator, creds_path, args) !void` — parse `room_id` + `message` → load credentials → init MatrixClient → `store.loadMegolmOutbound` → encrypt if needed → `client.sendRoomEvent` → print event_id
- [ ] 8.4 Add `cmdMembers(allocator, creds_path, args) !void` — parse `room_id` → open MatrixStore (readonly) → `store.getRoomMembers(room_id)` → print list
- [ ] 8.5 Wire commands in `main()` switch: `"rooms"` → `cmdRooms`; `"send"` → `cmdSend`; `"history"` → `cmdHistory`; `"members"` → `cmdMembers`
- [ ] 8.6 Update USAGE string with new subcommands
- [ ] 8.7 Run `zig build test --summary all` — zero leaks

## 9. Unseal Custom API Stub (`src/matrix/api_unseal.zig`)

- [ ] 9.1 Create `src/matrix/api_unseal.zig` with `UnsealApiClient` struct wrapping `*MatrixClient`
- [ ] 9.2 Fetch `https://keepsecret.io/docs/swagger.json` to enumerate custom endpoints
- [ ] 9.3 Implement each custom endpoint as a method on `UnsealApiClient`
- [ ] 9.4 Write at least one mock-transport test per endpoint
- [ ] 9.5 Run `zig build test --summary all` — zero leaks

## 10. Main Integration + Final Validation

- [ ] 10.1 Update `runRuntime` in `main.zig` to init MatrixStore + MatrixDaemon + UnsealChannel as handler, replacing the channel-loop-only approach
- [ ] 10.2 Update openspec `tasks.md` — mark all completed items `[x]`
- [ ] 10.3 Run `zig build test --summary all` — all tests pass, zero leaks
- [ ] 10.4 Run `zig fmt --check src/` — clean
- [ ] 10.5 Run `zig build -Doptimize=ReleaseSmall` — binary <= 1 MB
- [ ] 10.6 Commit all changes
