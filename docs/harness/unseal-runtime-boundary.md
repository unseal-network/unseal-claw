# Unseal Runtime Boundary

Long-lived maintenance constraints for the `unseal` runtime. This is a harness
document for coding agents and maintainers, not a product spec.

Use this document when changing:

- `src/unseal/matrix/**`
- `src/unseal/crypto/**`
- `src/unseal/runtime/**`
- `src/unseal/channel.zig`
- `src/unseal/protocol/a2d.zig`
- Matrix gateway handoff into local runtime execution

Primary upstream references for this subsystem:

- public HTTP contract: `https://keepsecret.io/docs/swagger.json`
- cloud A2D wire contract: `~/go/src/unseal-agents/packages/common/src/schemas/a2d.ts`
- cloud A2D handling: `~/go/src/unseal-agents/packages/api/src/routers/a2d.ts`
- cloud context assembly: `~/go/src/unseal-agents/packages/api/src/services/agent-context.ts`

---

## 1. Product Topology

The current product model is:

- each cloud agent already has its own cloud runtime
- a logged-in device runs a local extension runtime for one or more cloud agents
- Matrix A2D is the transport between cloud runtime and device runtime
- the device runtime provides local execution space, local tools, local skills,
  and private memory

The device is not a fake cloud `BOT_*` agent device. It is a user device that
can host multiple cloud-agent extensions at once.

The most important practical implication is:

> A2D chooses the device; the local runtime chooses how that verified cloud
> agent executes on the device.

---

## 2. Ownership Model

### 2.1 Shared `nullclaw` Ownership

Shared `nullclaw` still owns:

- generic providers
- generic tools
- generic memory backends
- generic session and runtime internals where they remain product-neutral

### 2.2 `unseal` Ownership

`unseal` owns:

- Matrix gateway and verified A2D ingress
- runtime lease acquisition and caching
- per-agent local runtime hosting on device
- cloud memory and skill integration for device execution
- A2D reply behavior and D2D room-persistence bridging

The rule is:

> if the behavior only exists because `unseal` devices are acting as cloud-agent
> extension runtimes, it belongs under `src/unseal/**`

---

## 3. Preferred Runtime Shape

The preferred execution seam is:

```text
verified Matrix gateway event
    -> decrypted io.unseal.a2d payload
    -> src/unseal/runtime/a2d_entry.zig
    -> local runtime manager / executor / tool executor
    -> A2D reply bridge and optional D2D room persistence
```

New runtime logic should be concentrated under:

- `src/unseal/runtime/**`

Use `src/unseal/channel.zig` and other transport files as adapters, not as the
place where runtime business logic grows.

Reference execution flow:

```text
verified A2D from cloud agent
    -> identify sender_user_id + sender_device_id
    -> resolve or refresh runtime lease
    -> dispatch by msgtype
         -> context.assign
         -> task.execute
         -> tool.execute
         -> task.progress / task.result
```

Reference lease-refresh flow:

```text
verified task.execute or tool.execute
    -> lookup lease by verified sender_user_id
    -> if missing or stale:
         -> send targeted context.request to verified sender_device_id
         -> accept context.assign
         -> update lease store
         -> warm runtime manager
    -> continue execution
```

Reference execution split:

```text
task.execute
    -> executor
    -> local agent turn
    -> optional reply_bridge call

tool.execute
    -> tool_executor
    -> structured tool result
    -> optional reply_bridge call
```

Reference Matrix runtime operating model:

```text
sync daemon
    -> long-running /sync
    -> decrypt
    -> project remote state into local store
    -> advance sync token

send command
    -> immediate outbound Matrix API call
    -> does not route through sync loop

read command
    -> immediate local database read
    -> does not query Matrix directly

readiness command
    -> immediate local database read
    -> derives rollout/readiness from persisted sync health and freshness
    -> keeps stale freshness separate from failure markers
    -> treats future timestamps as not ready
    -> does not query Matrix directly

shared health registry
    -> daemon-facing component state is refreshed from local Matrix store data
    -> uses persisted sync health and readiness only
    -> does not query Matrix directly
```

Post-login Matrix lifecycle rule:

```text
MAS setup
    -> obtain usable credentials
    -> bootstrap runtime profile
    -> enter formal sync-daemon lifecycle
    -> device verification subscribes to that lifecycle
    -> later runtime ingress uses the same lifecycle
```

Once credentials exist, do not introduce a separate temporary sync model that
diverges from the runtime's normal session-owned ingress path.

---

## 4. Approved Runtime Concepts

### 4.1 Runtime Lease

The canonical local state is a per-agent runtime lease derived from
`context.assign`.

It must include:

- verified remote sender identity
- `agent.id`
- provider/model/apiKey/baseUrl
- soul
- STS payload
- assignment time
- expiry time
- content hash

It must not include:

- full working-memory contents
- full skill bodies
- raw Matrix event envelopes

### 4.2 A2D Entry

All A2D runtime work should go through one explicit entry module that handles:

- `context.assign`
- `task.execute`
- `tool.execute`
- reply-oriented messages and metadata

Do not spread `msgtype` branching across random files.

### 4.3 Runtime Manager

One device can host multiple remote agents. New runtime work must assume:

- one local runtime instance per remote cloud agent
- no single global "current provider config"

### 4.4 Memory And Skill Clients

Cloud working memory and cloud skill discovery are separate planes:

- memory comes from working-memory APIs
- skills come from skill APIs plus STS-backed file access

Do not stuff memory bodies or skill bodies into the runtime lease.

### 4.5 Reply Bridge

Replies should be explicit and structured:

- `task.progress`
- `task.result`
- optional `d2d_payload`

The runtime may expose these as helpers or tools, but reply decisions should
stay inside the execution model.

### 4.6 Published API Usage

Treat these public routes as the current stable HTTP dependency surface:

- `GET /chatbot/v1/agents/{agent}/working-memory`
- `PUT /chatbot/v1/agents/{agent}/working-memory`
- `GET /chatbot/v1/rooms/{room_id}/working-memory`
- `PUT /chatbot/v1/rooms/{room_id}/working-memory`
