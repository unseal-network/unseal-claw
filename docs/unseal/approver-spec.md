# Approver Client Specification

> **Last updated**: 2026-04-04
> **Applies to:** nullclaw unseal channel (`src/channels/unseal.zig`,
> `src/channels/unseal_approval.zig`)

---

## 1. Overview

"Always-ask" mode requires explicit user approval before any task executes. When a task
arrives and approval is required, nullclaw does **not** dispatch it immediately. Instead,
it forwards an authorization request to every **approver device** owned by the same
Matrix user and waits for a response.

This document defines:
- What qualifies as an approver device
- The authorization flow from the approver's perspective
- Minimum UX requirements for any approver implementation
- Edge cases: concurrent tasks, timeout, denial, no approver devices

---

## 2. Approver Device Definition

An **approver device** is any Matrix device for the account owner that:

1. Is **not** a nullclaw unseal node (does **not** have `x.unseal.unit: true`)
2. Is **currently reachable** (seen online within the last 30 days per homeserver device list)

### 2.1 Detection

Query `GET /_matrix/client/v3/devices` and filter:

```
approver_devices = [
  d for d in devices
  if d.capabilities.get("x.unseal.unit") != true
]
```

If `approver_devices` is empty: immediately reject and emit an error. Do not wait.

---

## 3. Authorization Flow

```
  nullclaw unseal channel         Approver device(s)            nullclaw unseal channel
  ─────────────────────           ──────────────────            ────────────────────────
  Task arrives
       │
  Approval required?
       │ yes
  Insert into ApprovalTable
       │
  Query /devices, get approvers
       │
  Send x.unseal.authorize ──────▶  Display auth prompt
  to all approver devices           (task summary, timeout)
       │                                   │
  Start 30s timer                          │
       │                            User taps Approve / Deny
       │                                   │
       │                            Send x.unseal.authorized ──▶  Remove from ApprovalTable
       │                            OR x.unseal.denied        ──▶  Remove from ApprovalTable
       │                                                            Dispatch or reject task
  Timer fires (no response)
       │
  Remove from ApprovalTable
  Return error: authorization_timeout
```

### 3.1 First-Response Wins

Multiple approver devices may receive the same `x.unseal.authorize` event. The channel
accepts the **first** `x.unseal.authorized` or `x.unseal.denied` for a given `task_id`
and ignores subsequent responses.

### 3.2 ApprovalTable (nullclaw)

`unseal_approval.zig` implements `ApprovalTable`:
- Maps `request_id` → `PendingAuthRequest` (waiting channel)
- `handleAuthResponse()` resolves the pending request on receipt of D2D auth event
- Expired entries are swept by `sweepExpired()`

---

## 4. Event Reference

### 4.1 `x.unseal.authorize` (unseal node → approver)

```json
{
  "type": "x.unseal.authorize",
  "content": {
    "task_id":     "550e8400-e29b-41d4-a716-446655440000",
    "agent_id":    "agent.alice.example.com",
    "prompt":      "List all files in ~/Documents",
    "capabilities": ["shell"],
    "expires_at":  1711234567,
    "always_ask_reason": "shell capability requires approval"
  }
}
```

| Field | Type | Description |
|-------|------|-------------|
| `task_id` | string (UUID) | Unique task identifier. Echo this in the response. |
| `agent_id` | string | Identity of the requesting agent. |
| `prompt` | string | The user-visible task description. |
| `capabilities` | string[] | Capabilities this task will use. |
| `expires_at` | int (unix seconds) | Hard deadline. Approver SHOULD display countdown. |
| `always_ask_reason` | string? | Optional human-readable reason. |

### 4.2 `x.unseal.authorized` (approver → unseal node)

```json
{
  "type": "x.unseal.authorized",
  "content": {
    "task_id":    "550e8400-e29b-41d4-a716-446655440000",
    "approver_device_id": "ABCDEFGH"
  }
}
```

### 4.3 `x.unseal.denied` (approver → unseal node)

```json
{
  "type": "x.unseal.denied",
  "content": {
    "task_id":    "550e8400-e29b-41d4-a716-446655440000",
    "approver_device_id": "ABCDEFGH",
    "reason":     "User denied"
  }
}
```

`reason` is optional, for logging purposes only.

---

## 5. UX Requirements

Any Matrix client implementing approver functionality MUST meet these minimum requirements.

### 5.1 Prompt Display

The approver UI MUST show:

1. **Task prompt** — the full `prompt` field (truncated at 500 chars with "…" if longer)
2. **Requesting agent** — `agent_id`
3. **Capabilities requested** — human-readable list (e.g., "Shell execution, File read")
4. **Countdown timer** — seconds remaining until `expires_at`; update at least every 5s
5. **Two actions** — clearly labelled "Approve" and "Deny"

The approver UI MUST NOT auto-approve.

### 5.2 Capability Display

| Code | Display label |
|------|--------------|
| `shell` | Shell execution |
| `fs_read` | File read |
| `http` | HTTP request |
| `ai` | AI inference |

Unknown capability codes: display the raw string with a warning icon.

### 5.3 Expiry Handling

If `expires_at` is reached before the user responds:
- Dismiss the prompt automatically
- Show a toast/snackbar: "Task expired — no action taken"
- Do NOT send any event (the unseal node handles expiry independently)

### 5.4 Concurrent Pending Tasks

Multiple tasks may be pending simultaneously. The approver MUST handle this correctly:
- Display each pending task separately
- Responding to one task does not affect others
- Each task has its own independent countdown

---

## 6. Security Considerations

### 6.1 Prompt Injection

The `prompt` field comes from an AI agent. A compromised agent could craft a prompt to
trick the user into approving something unexpected.

Approver implementations MUST:
- Render `prompt` as plain text, never as HTML/Markdown
- Clearly label the prompt as "Task to execute"
- Display `agent_id` prominently

### 6.2 Replay Attacks

The `expires_at` field limits the replay window. The `ApprovalTable` ensures each
`task_id` can only be resolved once. Replayed responses for completed tasks are ignored.

### 6.3 Approver Spoofing

Only accept `x.unseal.authorized` / `x.unseal.denied` from devices belonging to the
**same Matrix user account** as the unseal node. Responses from other users are ignored.
