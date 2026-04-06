## MODIFIED Requirements

### Requirement: Unseal Uses Matrix as the Foundation
Unseal SHALL operate as an application layer on top of the completed headless Matrix client rather than as the owner of Matrix runtime correctness.

#### Scenario: Matrix runtime remains authoritative
- **WHEN** unseal receives or sends agent-related traffic
- **THEN** sync, encryption, session lifecycle, and persistence are handled by the Matrix client foundation rather than by an unseal-specific replacement flow

### Requirement: Agent Discovery Uses the Agents API
Unseal SHALL discover cloud agents through the agents API and target them by Matrix identity.

#### Scenario: Local search selects an agent by agents API result
- **WHEN** the local client searches available cloud agents
- **THEN** it selects an agent from the agents API result set and derives the target Matrix identity from that result

#### Scenario: Configuration request targets selected agent identity
- **WHEN** the local client requests configuration from a selected cloud agent
- **THEN** it sends the request to that agent’s Matrix `user_id` rather than broadcasting to unrelated local identities

### Requirement: Cloud-Agent-Initiated Contact Can Trigger Targeted Configuration Request
Unseal SHALL support configuration acquisition when a cloud agent contacts the local agent first.

#### Scenario: Cloud agent initiates contact
- **WHEN** a cloud agent sends task-related traffic to the local client before usable provider configuration is available locally
- **THEN** the local client can request configuration back from that same cloud agent identity

### Requirement: Unseal Message Routing Is Preserved on Top of Matrix Delivery
Unseal SHALL preserve its business-level A2D and D2D routing semantics while relying on Matrix delivery and encryption as the transport substrate.

#### Scenario: context.assign updates provider configuration state
- **WHEN** a configuration assignment payload is received through the Matrix-backed A2D path
- **THEN** the provider-configuration state is updated for runtime use

#### Scenario: task.execute reaches the local runtime
- **WHEN** a task-execution payload is received through the Matrix-backed A2D path
- **THEN** it is dispatched to the local runtime handler without bypassing Matrix transport correctness

#### Scenario: Approval traffic uses Matrix-backed D2D delivery
- **WHEN** approval-related D2D payloads are exchanged
- **THEN** they preserve their existing approval semantics while using the Matrix client as the delivery foundation
