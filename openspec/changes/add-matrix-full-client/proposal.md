# Change: Complete Headless Matrix Client Capabilities

## Why

NullClaw already has substantial Matrix and unseal integration work, but the product goal is stricter than "a Matrix-capable runtime that mostly works." The target is a headless Matrix client that behaves like a standard Matrix client in the areas that matter most to unseal: `/sync`, device and session lifecycle, to-device secure messaging, encrypted room messaging, durable runtime state, and agent-facing Matrix operations.

The current migration also means file layout and implementation details are in flux. This change therefore focuses on product capabilities and acceptance criteria rather than current source layout. Existing logic should be reused where valid, but completion is measured by externally visible Matrix behavior, not by whether a previous branch once implemented a similar function.

## What Changes

- Reframe the Matrix full-client change around product capability domains instead of implementation files
- Define completion criteria for a headless Matrix client with standard-client-level E2EE correctness
- Make `/sync` the runtime source of truth for device state, room state, to-device delivery, and encryption lifecycle
- Require both message receive and message send correctness:
  - to-device receive and send
  - encrypted room receive and send
- Require durable runtime storage sufficient for restart recovery and event history access
- Keep unseal as a business layer on top of the Matrix client, not as the owner of Matrix correctness

## Capability Domains

1. Sync Runtime
2. Device and Session Lifecycle
3. To-Device Secure Messaging
4. Encrypted Room Messaging
5. Matrix Runtime Storage
6. Headless Client Operations
7. Unseal Integration on Top of Matrix

## Impact

- Affected specs: `matrix-client`, `unseal-channel`
- Affected behavior: Matrix runtime correctness, encrypted messaging correctness, headless client usability, unseal-to-Matrix integration
- Primary acceptance focus:
  - standard Matrix `/sync` behavior
  - standard Matrix E2EE behavior after device verification is already complete
  - recoverable runtime state across restarts
- Explicit non-goals for this change:
  - SAS / emoji verification UX
  - UI client features
  - media, edits, reactions, receipts, and other secondary Matrix features unless they are required by the core headless client baseline
