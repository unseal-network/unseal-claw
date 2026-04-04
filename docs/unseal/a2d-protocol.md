# A2D Protocol Specification

**Event namespace:** `io.unseal.a2d`
**Status:** Current — matches deployed cloud agent implementation
**Last updated:** 2026-04-04
**Source of truth:** `unseal-agents/packages/common/src/schemas/a2d.ts`
**nullclaw implementation:** `src/protocol/a2d.zig`, `src/channels/unseal.zig`

---

## 1. Overview

The A2D (Agent-to-Device) protocol is the control channel between the cloud agent
(`unseal-agents`) and device execution nodes. All messages are sent as Matrix
**"to device" messages** with the single event type `io.unseal.a2d`.

In nullclaw this protocol is implemented in the `unseal` channel
(`src/channels/unseal.zig`), with protocol types in `src/protocol/a2d.zig`.

---

## 2. Message Format

All to-device messages use the Matrix event type `io.unseal.a2d`. The message subtype
is determined by a `msgtype` field inside the content. The current (preferred) format
uses a nested envelope:

```json
{
  "type": "io.unseal.a2d",
  "content": {
    "msgtype": "<subtype>",
    "content": { ... }
  }
}
```

An optional `room_id` field may appear at the top level for newer cloud agent versions.

The legacy format (still supported) omits the inner `content` wrapper and places
payload fields directly alongside `msgtype` at the top level.

nullclaw handles both: `parseMsgtype()` scans the outer JSON, and `extractInnerContent()`
extracts the inner object or falls back to the full object for legacy messages.

---

## 3. Message Types

### 3.1 Message Type Table

| `msgtype` | Direction | Description |
|-----------|-----------|-------------|
| `task.execute` | Cloud Agent → Device | Assign a task to run on the device |
| `context.request` | Device → Cloud Agent | Request agent context (credentials, config) |
| `context.assign` | Cloud Agent → Device | Deliver agent context |
| `task.result` | Device → Cloud Agent | Report task completion |
| `task.forward` | Cloud Agent → Device | Forward a raw Matrix PDU event |
| `task.progress` | Device → Cloud Agent | Report task progress |

### 3.2 `task.execute`

**Direction:** Cloud Agent → Device

```json
{
  "msgtype": "task.execute",
  "content": {
    "taskId": "550e8400-e29b-41d4-a716-446655440000",
    "prompt": "Run the test suite and report failures"
  }
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `taskId` | `string` | No | UUID for the task. If omitted, device generates one. |
| `prompt` | `string` | Yes | Natural-language task description. |

**nullclaw parsing:** `a2d.parseTaskExecuteContent()` on the inner content object.

### 3.3 `context.request`

**Direction:** Device → Cloud Agent

```json
{
  "msgtype": "context.request",
  "content": {
    "reason": "initial"
  }
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `reason` | `string` | No | `"initial"` or `"expired"`. |

**nullclaw serialization:** `a2d.serializeContextRequest()`. Sent on startup by
`UnsealChannel.sendContextRequest()`.

### 3.4 `context.assign`

**Direction:** Cloud Agent → Device

```json
{
  "msgtype": "context.assign",
  "content": {
    "agent": {
      "id": "agent-uuid",
      "apiKey": "sk-...",
      "baseUrl": "https://api.anthropic.com",
      "provider": "anthropic",
      "model": "claude-opus-4-5"
    },
    "soul": "You are a helpful assistant running on a device...",
    "expires_at": "2026-04-04T20:00:00Z"
  }
}
```

| Field | Type | Description |
|-------|------|-------------|
| `agent.apiKey` | `string` | LLM provider API key. |
| `agent.baseUrl` | `string` | LLM provider base URL. |
| `agent.provider` | `string` | Provider name (e.g., `"anthropic"`). |
| `agent.model` | `string` | Model name (e.g., `"claude-opus-4-5"`). |
| `soul` | `string` | System prompt for the device agent. |
| `expires_at` | `string` | ISO 8601 timestamp when credentials expire. |

**nullclaw parsing:** `a2d.parseContextAssignContent()` handles both nested `agent`
sub-object (current) and flat top-level fields (legacy). Credentials are pushed to
`ProviderConfigQueue` in `unseal_provider_queue.zig`.

### 3.5 `task.result`

**Direction:** Device → Cloud Agent

```json
{
  "msgtype": "task.result",
  "content": {
    "task_id": "550e8400-e29b-41d4-a716-446655440000",
    "status": "completed",
    "message": "All 47 tests passed.",
    "error": null
  }
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `task_id` | `string` | Yes | Must match `taskId` from the originating `task.execute`. |
| `status` | `string` | Yes | `"completed"` or `"failed"`. |
| `message` | `string` | No | Human-readable result summary (on success). |
| `error` | `string` | No | Error description (on failure). |

**nullclaw serialization:** `a2d.serializeTaskResult()`. Called from `vtableSend` in
`UnsealChannel`.

### 3.6 `task.progress`

**Direction:** Device → Cloud Agent

```json
{
  "msgtype": "task.progress",
  "content": {
    "task_id": "550e8400-e29b-41d4-a716-446655440000",
    "status": "running",
    "progress": {
      "percent": 45,
      "message": "Running test suite (23/47 complete)"
    }
  }
}
```

**nullclaw serialization:** `a2d.serializeTaskProgress()`.

---

## 4. Routing Logic (nullclaw)

`UnsealChannel.dispatchA2DContent()` routes by calling `a2d.parseMsgtype()` (zero-alloc):

```
Receive io.unseal.a2d to-device event
    │
    ▼
parseMsgtype(content_json) → A2DMsgtype enum
    │
    ├── .context_assign  → handleContextAssign → ProviderConfigQueue.push()
    ├── .task_execute    → extractInnerContent → parseTaskExecuteContent → dispatch_fn
    └── other / unknown  → discard
```

---

## 5. Context Lifecycle

```
Channel starts
    │
    ▼
sendContextRequest(reason: "initial")
    │
    ▼ (cloud agent response, synchronous)
context.assign arrives → parseContextAssignContent → ProviderConfigQueue.push()
    │
    ├── Schedule re-request before expires_at (TODO: timer not yet wired)
    │
    ▼
Tasks execute using ProviderConfigQueue.peek() credentials
```

---

## 6. Relationship to Other Specs

| Document | Relationship |
|----------|-------------|
| `docs/unseal/approver-spec.md` | D2D always-ask approval flow |
| `docs/unseal/mas-setup.md` | First-launch registration and cross-signing |
</content>
</invoke>