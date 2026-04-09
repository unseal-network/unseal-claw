## ADDED Requirements

### Requirement: A2D Capability Discovery Must Expose Execution Routing

The system SHALL expose enough capability metadata for a cloud agent to decide
whether a discovered capability must be invoked through `tool.execute` or
`task.execute`.

#### Scenario: Direct tool capability advertises tool route

- **GIVEN** a discovered direct tool capability
- **WHEN** the device returns `capability.list.result` or
  `capability.describe.result`
- **THEN** the descriptor includes `direct_callable = true`
- **AND** the descriptor includes `invoke_via = "tool.execute"`
- **AND** the descriptor includes a stable `invoke_name`

#### Scenario: Discovery-only skill advertises task route

- **GIVEN** a discovered skill that cannot be invoked directly
- **WHEN** the device returns its capability descriptor
- **THEN** the descriptor keeps `kind = "skill"`
- **AND** the descriptor includes `requires_agent = true`
- **AND** the descriptor includes `invoke_via = "task.execute"`

### Requirement: Callable Skills Remain Skills While Supporting Tool Execution

The system SHALL allow skills to remain semantically `kind = "skill"` while
still being callable through `tool.execute` when the runtime exposes an
explicit callable skill boundary.

#### Scenario: Callable skill discovery preserves skill identity

- **GIVEN** a skill is exposed as remotely callable
- **WHEN** the device returns its capability descriptor
- **THEN** `kind = "skill"` remains unchanged
- **AND** `direct_callable = true`
- **AND** `requires_agent = false`
- **AND** `invoke_via = "tool.execute"`

#### Scenario: Callable skill executes through tool path

- **GIVEN** a callable skill capability advertises a stable `invoke_name`
- **WHEN** the cloud sends `tool.execute` using that `invoke_name`
- **THEN** the device resolves the callable skill
- **AND** emits `tool.accepted`
- **AND** emits terminal `tool.result`

### Requirement: Task Replies Must Use The V1 A2D Envelope

The system SHALL emit `task.progress` and `task.result` using the same v1 A2D
envelope model used by other reply messages.

#### Scenario: Task progress includes v1 metadata

- **GIVEN** the device sends `task.progress`
- **WHEN** the message is serialized
- **THEN** it includes the v1 reply envelope fields
- **AND** it is not emitted as a legacy flat payload

#### Scenario: Task result includes v1 metadata

- **GIVEN** the device sends `task.result`
- **WHEN** the message is serialized
- **THEN** it includes the v1 reply envelope fields
- **AND** it is not emitted as a legacy flat payload

### Requirement: Device Capability Discovery Must Be Explicit

The system SHALL treat `include_device_caps = true` as a real discovery request
rather than a no-op flag.

#### Scenario: Device capability list returns explicit inventory

- **GIVEN** the caller sends `capability.list` with `include_device_caps = true`
- **WHEN** the device builds the capability response
- **THEN** it returns an explicit device capability inventory
- **AND** that inventory is separate from tool and skill discovery

#### Scenario: Device capability describe resolves stable device capability names

- **GIVEN** a device capability has been listed with a stable name
- **WHEN** the caller sends `capability.describe` for that name
- **THEN** the device returns a matching device capability descriptor

### Requirement: Declared A2D Control Surfaces Must Not Be Silently Ignored

The system SHALL either implement or deterministically reject declared A2D
control and lifecycle messages.

#### Scenario: Task cancel is handled explicitly

- **GIVEN** the cloud sends `task.cancel`
- **WHEN** the device receives the message
- **THEN** the device either performs task cancellation
- **OR** returns an explicit protocol or business rejection
- **AND** it does not silently ignore the message

#### Scenario: Tool control messages are handled explicitly

- **GIVEN** the cloud sends `tool.progress`, `tool.output`, or `tool.cancel`
- **WHEN** the device receives or emits those surfaces
- **THEN** the device either handles them according to runtime support
- **OR** returns an explicit deterministic rejection
- **AND** the messages are not silently dropped as unsupported implicit no-ops
