## MODIFIED Requirements

### Requirement: UnsealChannel Sync and Dispatch
UnsealChannel SHALL no longer own a Matrix sync loop. Instead, it SHALL register itself as an `EventHandler` vtable with a `MatrixDaemon` instance. The daemon runs the sync loop and calls `UnsealChannel.handleA2D` or `UnsealChannel.handleD2D` synchronously for each dispatched event. The existing A2D content routing logic (task.execute, context.assign, etc.) and D2D approval-table routing are preserved unchanged inside these handler methods.

#### Scenario: UnsealChannel registers as daemon handler on start
- **WHEN** `vtableStart` is called
- **THEN** `UnsealChannel.eventHandler()` is called and the returned `EventHandler` vtable is registered with the `MatrixDaemon` via `daemon.registerHandler`; no direct call to `/sync` is made by UnsealChannel itself

#### Scenario: A2D task.execute dispatched to agent
- **WHEN** the MatrixDaemon calls `handleA2D` with a content_json containing `msgtype=task.execute`
- **THEN** the existing `dispatchA2DContent` logic extracts the prompt and calls the registered `dispatch_fn`

#### Scenario: context.assign updates provider queue
- **WHEN** the MatrixDaemon calls `handleA2D` with a content_json containing `msgtype=context.assign`
- **THEN** the existing `handleContextAssign` logic parses the credentials and pushes them to `provider_queue`

#### Scenario: D2D auth response updates approval table
- **WHEN** the MatrixDaemon calls `handleD2D` with an auth response content_json
- **THEN** `approval_table.handleAuthResponse` is called with the content_json

#### Scenario: vtableSend uses Megolm A2D encryption
- **WHEN** `vtableSend` is called to send a reply
- **THEN** `key_manager.megolmEncryptA2D` is used to encrypt the content; if `is_new_session=true`, `key_manager.olmEncryptToDevice` sends the room key via `m.room.encrypted` to-device before sending the `io.unseal.a2d` event

## REMOVED Requirements

### Requirement: UnsealChannel Sync Loop Ownership
**Reason**: The sync loop is now owned by `MatrixDaemon`. UnsealChannel becomes a pure handler. The `syncOnce` method, internal `olmDecrypt`, and `parseOlmInnerEvent` are removed from UnsealChannel as their logic has been moved to `KeyManager` and `MatrixDaemon`.
**Migration**: Code that previously called `UnsealChannel.syncOnce` must instead call `MatrixDaemon.run()` and register an `EventHandler`.
